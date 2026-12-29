"""Run with Python 3, Playwright, Pillow and a local Chrome/Chromium installation."""

import io
import shutil
from pathlib import Path
from urllib.parse import urlparse

from PIL import Image, ImageChops
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
ASSET = ROOT / "android/app/src/main/assets/reader_epub.js"
CASES = {
    f"/test/{name.name}": name
    for name in (ROOT / "test").glob("reader_epub_*_test.html")
}


def serve(route):
    # Use a fresh document for every boot. No network or running app is needed.
    path = urlparse(route.request.url).path
    if path == "/android/app/src/main/assets/reader_epub.js":
        route.fulfill(path=ASSET, content_type="application/javascript")
    elif path in CASES:
        route.fulfill(path=CASES[path], content_type="text/html; charset=utf-8")
    else:
        route.abort()


def load(page, case, query=""):
    page.goto(f"http://localhost/test/reader_epub_{case}_test.html{query}")
    page.wait_for_function("/^(PASS|FAIL)/.test(document.title)")
    if page.title() != "PASS":
        raise AssertionError(f"{case}{query} at {page.viewport_size}: {page.title()}")


def check_ink(page, label, marked, spread=False):
    # Compare red dominance, not absolute RGB cutoffs. LCD antialiasing
    # gives dark control text orange fringes on some Linux runners. The
    # #d91333 probe exceeds both other channels by at least 166 levels.
    raw = page.screenshot()
    picture = Image.open(io.BytesIO(raw)).convert("RGB")
    red, green, blue = picture.split()
    dominance = ImageChops.subtract(red, ImageChops.lighter(green, blue))
    ink = dominance.point(lambda v: 255 if v > 100 else 0)
    bounds = ink.getbbox()
    # Require ink on the source page too: a missing asset cannot pass.
    in_gutter = spread and bounds and bounds[0] < picture.width / 2
    if bool(bounds) != marked or in_gutter:
        failure = Path("epub-pixel-failure.png")
        failure.write_bytes(raw)
        raise AssertionError(
            f"{label} at {page.url} {page.viewport_size}: expected marked={marked}, "
            f"found {bounds}, screenshot saved to {failure}"
        )


def columns(page, query):
    load(page, "columns", query)
    count = page.evaluate("pixelProbe.count")
    spread = page.evaluate("pixelProbe.columns === 2")
    # Check both directions, including a return from the final spread.
    for index in [*range(count), *range(count - 2, -1, -1)]:
        name = page.evaluate("i => pixelProbe.show(i)", index)
        check_ink(page, f"{name} page {index}", index % 2 == 0, spread and index < count - 1)
    print(f"PASS {page.viewport_size} {query} ({2 * count - 1} frames)", flush=True)


def main():
    with sync_playwright() as playwright:
        chrome = shutil.which("google-chrome") or shutil.which("chromium")
        browser = playwright.chromium.launch(
            executable_path=chrome, args=["--disable-lcd-text"]
        )
        for width, height, density in [(360, 720, 2), (393, 873, 1.5), (782, 664, 1)]:
            page = browser.new_page(
                viewport={"width": width, "height": height}, device_scale_factor=density,
                is_mobile=True, has_touch=True,
            )
            page.route("**/*", serve)
            load(page, "image_paging")
            for style in ["app", "publisher"]:
                columns(page, f"?{style}" + ("&spread" if width > 600 else ""))
            load(page, "columns", "?flow")
            check_ink(page, "natural break", False)
            offset = page.evaluate("pixelProbe.offset")
            load(page, "columns", f"?flow&offset={offset}")
            check_ink(page, "restored page", False)
            page.close()
        # The older desktop fixture intentionally has no mobile viewport meta.
        page = browser.new_page(viewport={"width": 392, "height": 850})
        page.route("**/*", serve)
        load(page, "paging")
        browser.close()
    print("EPUB pagination, image bounds, pixels and resume checks passed.")


if __name__ == "__main__":
    main()
