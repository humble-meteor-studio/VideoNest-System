set -eu
mkdir -p {home,tmp,profile}
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$PWD/modules" -I "$2" -L "$2" -lPlayerCore "$1.swift" -o "$1"
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
"./$1" "${3:-all}"
