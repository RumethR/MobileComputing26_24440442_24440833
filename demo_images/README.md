# Demo images

Photos in this folder are loaded into an Android emulator or iOS simulator by
[`load_demo_images.sh`](../load_demo_images.sh), so Photo Bridge has real photos
to upload during a demo.

- Supported files: `.jpg`, `.jpeg`, `.png`, `.heic`, `.gif`, `.webp`, `.mp4`, `.mov`.
  Anything else in this folder (such as this README) is ignored.
- Use a few large photos (several MB each) so the transfer is easy to see.
- **Android:** photos go to `/sdcard/Pictures/PhotoBridgeDemo/` and show up in the gallery and photo picker.
- **iOS:** photos are added to the simulator's Photos library.

Start the emulator or simulator **before** running the script.

| Host    | Android emulator | iOS simulator |
|---------|------------------|---------------|
| macOS   | ✅               | ✅            |
| Windows | ✅ (Git Bash)    | ❌ needs a Mac and Xcode |

---

## macOS

All commands run from the repo root in Terminal.

### Android emulator

1. Make sure `adb` is on your PATH. With a default Android Studio install, it is at:

   ```bash
   export PATH="$PATH:$HOME/Library/Android/sdk/platform-tools"
   ```

2. Start an emulator from Android Studio's Device Manager (or `emulator -avd <name>`).
3. Run:

   ```bash
   chmod +x load_demo_images.sh   # first time only
   ./load_demo_images.sh android
   ```

### iOS simulator

1. Install Xcode and its command line tools (`xcode-select --install`).
2. Boot a simulator: open Xcode → Open Developer Tool → Simulator, or run `open -a Simulator`.
3. Run:

   ```bash
   ./load_demo_images.sh ios
   ```

### Both at once

With an emulator and a simulator both running:

```bash
./load_demo_images.sh
```

---

## Windows

Windows can only seed the **Android emulator**. iOS simulators need macOS.

The script is a bash script, so run it with **Git Bash**, not WSL.
In PowerShell, plain `bash` usually opens WSL (`C:\Windows\System32\bash.exe`).
WSL can't reach the Windows emulator, so call Git Bash by its full path.

### Android emulator, from PowerShell

1. Start an emulator from Android Studio's Device Manager.
2. From the repo root, add `adb` to PATH for this window, then run the script:

   ```powershell
   $env:Path += ";$env:LOCALAPPDATA\Android\Sdk\platform-tools"
   & "C:\Program Files\Git\bin\bash.exe" ./load_demo_images.sh android
   ```

   To skip the first line in future, add
   `%LOCALAPPDATA%\Android\Sdk\platform-tools` to your user PATH
   (Start → "Edit environment variables for your account").

### Android emulator, from Git Bash

```bash
export PATH="$PATH:$LOCALAPPDATA/Android/Sdk/platform-tools"
./load_demo_images.sh android
```

---

## Options

| Command / variable | What it does |
|--------------------|--------------|
| `./load_demo_images.sh` | Seed every running device it can find |
| `./load_demo_images.sh android` | Android only |
| `./load_demo_images.sh ios` | iOS only |
| `./load_demo_images.sh android --clear` | Delete earlier demo photos on the emulator first |
| `ANDROID_SERIAL=emulator-5554 ./load_demo_images.sh android` | Choose the Android device when several are attached (`adb devices` lists them) |
| `IOS_SIM=<UDID> ./load_demo_images.sh ios` | Choose a simulator other than the booted one (`xcrun simctl list devices` lists them) |

## Troubleshooting

- **"adb not found on PATH"**: add `platform-tools` to PATH as shown above.
- **"no device/emulator connected"**: start the emulator first, and check it appears in `adb devices`.
- **"no booted simulator"**: boot one in the Simulator app first.
- **Photos don't appear in the Android gallery**: close and reopen the gallery app, or restart the emulator.
  The script already asks Android to rescan the folder.
- **"No images in demo_images/"**: add at least one supported photo to this folder.
