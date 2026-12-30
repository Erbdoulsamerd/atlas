#!/bin/zsh
# Builds Atlas.app next to this script. Needs only Apple's Command Line Tools.
set -e
cd "${0:a:h}"
# The recogniser's weights are too big for the repository, so they come from its "model-1" release the first time
W=Model/Pictures.mlmodelc/weights/weight.bin; SUM=da086438b60ada3566f8c91bd8a632462f28d344186e7f60cb5abd223d2e99a8
if [ ! -f $W ]; then
  mkdir -p ${W:h}; curl -fL --progress-bar -o $W.part https://github.com/Erbdoulsamerd/atlas/releases/download/model-1/weight.bin
  echo "$SUM  $W.part" | shasum -a 256 -c - >/dev/null || { rm -f $W.part; echo "The model did not download correctly. Please try again."; exit 1; }
  mv $W.part $W
fi
APP=Atlas.app
rm -rf $APP; mkdir -p $APP/Contents/{MacOS,Resources}
swiftc -O -wmo -num-threads 6 -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library Sources/*.swift -o $APP/Contents/MacOS/Atlas
cp Info.plist $APP/Contents/
[ -f Atlas.icns ] && cp Atlas.icns $APP/Contents/Resources/
cp -Rc Model $APP/Contents/Resources/     # -c shares the space on disk instead of using it twice
codesign --force --sign - $APP
echo "Built $APP"
