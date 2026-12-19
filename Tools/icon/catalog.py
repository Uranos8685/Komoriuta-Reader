"""Build Assets.xcassets with a tvOS layered App Icon and Top Shelf images."""
import json, os, shutil, sys

SRC, DST = sys.argv[1], sys.argv[2]
BRAND = os.path.join(DST, "App Icon & Top Shelf Image.brandassets")
INFO = {"author": "xcode", "version": 1}


def write(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)


def imageset(path, files, idiom="tv"):
    """files: list of (scale, filename-in-SRC)"""
    os.makedirs(path, exist_ok=True)
    images = []
    for scale, fn in files:
        shutil.copy(os.path.join(SRC, fn), os.path.join(path, fn))
        images.append({"idiom": idiom, "scale": scale, "filename": fn})
    write(os.path.join(path, "Contents.json"), {"images": images, "info": INFO})


def imagestack(path, sizes):
    """sizes: list of (scale, pixel tag) for each layer"""
    layers = []
    for name in ("Front", "Middle", "Back"):
        lp = os.path.join(path, f"{name}.imagestacklayer")
        write(os.path.join(lp, "Contents.json"), {"info": INFO})
        imageset(os.path.join(lp, "Content.imageset"),
                 [(scale, f"{name.lower()}_{tag}.png") for scale, tag in sizes])
        layers.append({"filename": f"{name}.imagestacklayer"})
    write(os.path.join(path, "Contents.json"), {"layers": layers, "info": INFO})


if os.path.exists(DST):
    shutil.rmtree(DST)
write(os.path.join(DST, "Contents.json"), {"info": INFO})
imagestack(os.path.join(BRAND, "App Icon.imagestack"), [("1x", "400"), ("2x", "800")])
imagestack(os.path.join(BRAND, "App Icon - App Store.imagestack"), [("1x", "1280")])
imageset(os.path.join(BRAND, "Top Shelf Image.imageset"), [("1x", "topshelf_1920.png"), ("2x", "topshelf_3840.png")])
imageset(os.path.join(BRAND, "Top Shelf Image Wide.imageset"), [("1x", "topshelf_2320.png"), ("2x", "topshelf_4640.png")])
write(os.path.join(BRAND, "Contents.json"), {
    "assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ],
    "info": INFO,
})
print("ok")
