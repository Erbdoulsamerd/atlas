#!/bin/zsh
# Packs Atlas.app (run build.sh first) into Atlas.dmg: open it and drag Atlas to Applications.
set -e
cd "${0:a:h}"
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
cp -Rc Atlas.app $T/; cp Model/LICENSE "$T/Model licence (SigLIP 2, Apache 2.0).txt"; ln -s /Applications $T/Applications
hdiutil create -quiet -ov -volname Atlas -srcfolder $T -fs HFS+ -format ULFO Atlas.dmg
echo "Made Atlas.dmg"
