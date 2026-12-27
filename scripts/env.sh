# Sourced by the other scripts. With only the Command Line Tools:
# - the macOS 27 SDK makes SwiftUI's @State a macro whose plugin ships with Xcode, so use the 26 SDK
# - Swift Testing isn't on the default search paths
DEV="$(xcode-select -p)"
TEST_FLAGS=()
case "$DEV" in
  */CommandLineTools)
    export SDKROOT="$DEV/SDKs/MacOSX26.sdk"
    F="$DEV/Library/Developer/Frameworks"
    TEST_FLAGS=(-Xswiftc -plugin-path -Xswiftc "$DEV/usr/lib/swift/host/plugins/testing"
      -Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" -Xlinker -rpath -Xlinker "$F"
      -Xlinker -rpath -Xlinker "$DEV/Library/Developer/usr/lib") ;;
esac
