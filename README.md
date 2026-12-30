# Atlas

Every image on this Mac, as a globe, a colour gradient or one of several other shapes, filterable by what is in them. Native Swift and Metal, nothing leaves the machine.

## Install

Needs a Mac with Apple silicon and macOS 15 or later.

1. Download `Atlas.dmg` from the [latest release](https://github.com/Erbdoulsamerd/atlas/releases/latest), open it and drag Atlas to Applications.
2. Open Atlas. macOS will block it the first time, because the app is not signed with an Apple Developer account. Go to System Settings, Privacy & Security, scroll down and click Open Anyway.

## Build it yourself

`./build.sh` (needs Apple's Command Line Tools), then copy `Atlas.app` to Applications. The first build downloads the recogniser's weights (185 MB) from the `model-1` release. `./dmg.sh` packs the app into a disk image.

- `Library.swift` finds images, keeps the index current. `Thumbnailer.swift` decodes them.
- `Tags.swift` works out what is in each picture with macOS's own Vision recogniser.
- `Recogniser.swift` adds garments, mockups, logos and design work, using the picture half of Google's SigLIP 2 in `Model/`.
- `Layout.swift` arranges them. `Stage.swift` and `Shaders.swift` draw and move them.
- `Interface.swift` is everything on top. `icon.swift` draws the icon.

Thumbnails live in `~/Library/Caches/local.atlas.images` and can be deleted at any time; Atlas rebuilds them.


`Model/Pictures.mlmodelc` is SigLIP 2 base (patch16-256) by Google, Apache 2.0 (see `Model/LICENSE`), converted to Core ML by Fluid Inference:
https://huggingface.co/FluidInference/siglip2-base-patch16-256-coreml
Cut-offs in `Model/tags.txt` can be edited freely (higher is stricter); raise `Tagger.version` afterwards. New or reworded
descriptions also need new numbers in `words.bin`, which takes the text half of the model from the same page.
