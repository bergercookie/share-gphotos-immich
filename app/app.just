# Fetch the packages in pubspec.lock
setup:
    flutter pub get --enforce-lockfile

# Format, analyze and test
check: format-check analyze test

# Format the code
format:
    dart format lib test tool

[private]
format-check:
    dart format --output=none --set-exit-if-changed lib test tool

# Run the analyzer
analyze:
    flutter analyze --fatal-infos

# Run the tests, for example: just app::test test/sync_test.dart
test *args:
    flutter test --timeout 60s {{ args }}

# Run the app on a connected phone
run *args:
    flutter run {{ args }}

# Save pictures of the main screens to app/build/screenshots
screenshots:
    flutter test --timeout 120s tool/screenshots.dart

# Redraw the launcher icons (needs Node with Playwright)
icons:
    node tool/icons.js
