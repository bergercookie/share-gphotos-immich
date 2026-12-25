set shell := ["bash", "-euo", "pipefail", "-c"]

version := env('APP_VERSION', 'dev')

# Rises every minute, because Android refuses to install a lower number
build_number := env('BUILD_NUMBER', `echo $(( $(date +%s) / 60 ))`)
dist := source_directory() / '../../dist'
key_folder := env('KEY_FOLDER', home_directory() / 'share-gphotos-immich-key')

# A debug APK, to see that everything compiles
debug:
    cd .. && flutter build apk --debug --target-platform android-arm64

# An APK signed with the release key, see `keystore`
apk: && verify
    cd .. && flutter build apk --release --target-platform android-arm,android-arm64 \
        --build-name='{{ version }}' --build-number='{{ build_number }}' --dart-define=APP_VERSION='{{ version }}'
    mkdir -p '{{ dist }}'
    cp ../build/app/outputs/flutter-apk/app-release.apk '{{ dist }}/share-gphotos-immich-{{ version }}.apk'

# A release APK with this computer's debug key. Official versions cannot update it
apk-debug-signed:
    DEBUG_SIGNED=1 just android::apk

# Show who signed the APK
verify:
    "$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)/apksigner" verify --print-certs '{{ dist }}/share-gphotos-immich-{{ version }}.apk' | tee '{{ dist }}/certificate.txt'

# Create the release key, as one file for each of the four repository secrets
keystore:
    #!/usr/bin/env bash
    set -euo pipefail
    umask 077
    folder='{{ key_folder }}'
    if [ -e "$folder" ]; then
        echo "$folder already exists. A new key would make updates impossible, so nothing was changed." >&2
        exit 1
    fi
    mkdir -p "$folder"
    ANDROID_KEYSTORE_PASSWORD=$(openssl rand -hex 24)
    export ANDROID_KEYSTORE_PASSWORD
    keytool -genkeypair -storetype PKCS12 -keystore "$folder/release.p12" -alias release \
        -keyalg RSA -keysize 4096 -validity 20000 -dname 'CN=share-gphotos-immich' \
        -storepass:env ANDROID_KEYSTORE_PASSWORD
    openssl base64 -A -in "$folder/release.p12" > "$folder/ANDROID_KEYSTORE_BASE64"
    printf %s "$ANDROID_KEYSTORE_PASSWORD" > "$folder/ANDROID_KEYSTORE_PASSWORD"
    printf %s release > "$folder/ANDROID_KEY_ALIAS"
    # A PKCS12 keystore uses one password for the file and the key.
    printf %s "$ANDROID_KEYSTORE_PASSWORD" > "$folder/ANDROID_KEY_PASSWORD"
    echo "Created $folder. Keep a backup: without this key, installed apps cannot be updated."
    echo "Next: just android::secrets"

# Store the release key as GitHub repository secrets (needs `gh auth login`)
secrets:
    for name in ANDROID_KEYSTORE_BASE64 ANDROID_KEYSTORE_PASSWORD ANDROID_KEY_ALIAS ANDROID_KEY_PASSWORD; do \
        gh secret set "$name" --repo bergercookie/share-gphotos-immich < '{{ key_folder }}'/"$name"; \
    done

# Build with the key that `keystore` created
apk-local:
    ANDROID_KEYSTORE_PATH='{{ key_folder }}/release.p12' \
    ANDROID_KEYSTORE_PASSWORD="$(cat '{{ key_folder }}/ANDROID_KEYSTORE_PASSWORD')" \
    ANDROID_KEY_ALIAS="$(cat '{{ key_folder }}/ANDROID_KEY_ALIAS')" \
    ANDROID_KEY_PASSWORD="$(cat '{{ key_folder }}/ANDROID_KEY_PASSWORD')" just android::apk
