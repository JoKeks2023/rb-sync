# Installation

Open the repository folder as a Swift package in Xcode. Select the executable scheme and My Mac, then build. Locate rb-sync in the build products and copy it to a directory on your PATH. Build on each target architecture. The package targets macOS 12 or later. Intel, older operating systems and SMB servers require validation before production use.

Mount the share in Finder. Create a dedicated empty directory there. Grant access only to trusted devices. Allow enough space for complete snapshots, staging and retained backups. Use a local APFS library with an existing parent directory.

## Desktop app

With Python 3 available for icon generation, build in Xcode and run this from the checkout with the path to the product you just built.

```sh
bash Scripts/package.sh "/path/to/rb-sync"
open ".build/RB Sync.app"
```

The script packages four locally signed apps. Copy RB Sync.app and its RB, T3 and T4 launchers together into a folder under Applications. Keep the original names. Quit any older running copy before starting the new version. Click Dock Apps… to locate the launchers and drag them to the Dock. Closing its window leaves the waveform menu available. Choose Quit RB Sync to exit. Local builds are not notarized.
