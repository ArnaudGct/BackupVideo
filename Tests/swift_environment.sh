# Shared by the standalone regression runners.
if [[ -z ${DEVELOPER_DIR:-} && -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
export SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
compiler="$(xcrun --find swiftc)"
output="${BACKUPVIDEO_TEST_BUILD:-.build/qa}"
cache="$output/module-cache"
mkdir -p "$cache"
