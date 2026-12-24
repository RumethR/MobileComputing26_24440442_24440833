# Backend (edge node)

The edge node is part of the shared Flutter codebase, not a separate project.
Source: `mobile_app/lib/desktop/`, entry point `mobile_app/lib/main_desktop.dart`

Run on desktop:
    cd mobile_app
    flutter pub get
    flutter run -d windows -t lib/main_desktop.dart   # or -d macos

Build a release:
    flutter build windows -t lib/main_desktop.dart

The mobile client uses `-t lib/main_mobile.dart` instead.
