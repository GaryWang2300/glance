# Picks the macOS SDK. The Command Line Tools' macOS 27 SDKs can't build SwiftUI's @State without Xcode, so use their newest macOS 26 one.
tools=/Library/Developer/CommandLineTools
if [[ -z $SDKROOT && $(xcode-select -p 2>/dev/null) == $tools ]]; then
  sdks=($tools/SDKs/MacOSX26*.sdk(Nn))
  if (( $#sdks )); then export SDKROOT=$sdks[-1]
  else echo "Glance needs Xcode 26 or later, or Command Line Tools that include a macOS 26 SDK."; exit 1; fi
fi
