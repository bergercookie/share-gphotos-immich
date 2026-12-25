# Every task of this project. Run `just` to list them.

# The Flutter app: tests, analyzer, screenshots
mod app 'app/app.just'

# APKs and the key that signs them
mod android 'app/android/android.just'

# The checks for leaked secrets, known vulnerabilities and unsafe workflows
mod security '.github/security.just'

[private]
default:
    @just --list --list-submodules

# Everything CI checks, except building the APK
check: app::check security::check
