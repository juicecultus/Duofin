# Reelfin

Reelfin is a free, open-source Jellyfin client for iOS and macOS. The iOS app is an independent fork of [Swiftfin](https://github.com/jellyfin/Swiftfin) with support for iPhone Duo. The native Mac app lives in [mac-native](mac-native).

- Adaptive browsing across the outer and inner displays.
- Playback uses the available display area and keeps video above the fold in laptop pose.
- Original and Fill playback modes, with glass controls that respect system accessibility settings.
- Your own Jellyfin server, your media, your choice.

## Availability

The iOS app is available on the [App Store](https://apps.apple.com/app/id6827122817). The native macOS app is a development build.

## Source and licence

Reelfin is distributed under the [Mozilla Public License 2.0](LICENSE.md). Copyright and attribution for Jellyfin and Swiftfin contributors are retained. Modified covered source files are available in this repository. Dependency licences remain applicable to their respective components.

Reelfin’s original icon uses two offset swept fins in copper and gold, composed as native glass layers in Icon Composer. It does not use the Jellyfin logo.

Justinian maintains Reelfin. Please report Reelfin issues in this repository.

## Build

### iOS

Open `Swiftfin.xcodeproj` in Xcode 27.1 or later and select the Swiftfin scheme. Set your signing team in the ignored `XcodeConfig/DevelopmentTeam.xcconfig`. The project uses the local [CollectionVGrid package](Packages/CollectionVGrid).

### macOS

Open `mac-native/ReelfinMac.xcodeproj` and select the Reelfin scheme. The native app requires macOS 27 or later. The [XcodeGen specification](mac-native/project.yml) is included for regenerating the project.

See [Duo development](Documentation/duo-development.md), [validation](Documentation/duo-validation.md), and [upstream documentation](Documentation/upstream-readme.md).
