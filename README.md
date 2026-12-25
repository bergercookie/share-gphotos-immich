# share-gphotos-immich

An Android app that shares photos to a Google Photos album and an Immich album at the same time.

It runs entirely on your phone and talks straight to your Immich and to Google.

## How it works

1. **Connect Immich** with its address and your email and password, or an API key.
2. **Pair albums.** Choose an Immich album and the Google Photos album that belongs with it.
3. **Share.** Select photos in any gallery, tap Share, choose *share-gphotos-immich*, and pick one or more pairs.

The photos go to Immich right away. What happens on the Google side depends on the album:

| Google Photos album | What you do | Setup |
| --- | --- | --- |
| **One you already have** | You add the photos to the album yourself in Google Photos. The app takes you there and keeps track of what is missing | None |
| **One this app creates** | Nothing, the app fills it | [Once, in Google Cloud](docs/google-photos.md) |

Google does not let any app add photos to an album that the app did not create, or list such albums. Sharing to Google Photos only uploads to the library, not to an album. That is why existing albums need these steps.

To have an existing album fill itself from now on, let the app create a new one, then add the old album's photos to it once in Google Photos.

Photos that reach a paired Immich album another way are found when you open the app. They then go to Google Photos as well, or wait for you to add them.

### Limits

- Photos that someone adds directly in Google Photos do not reach Immich. Google hides every photo from the app that the app did not upload. Share such photos from Google Photos to this app instead.
- Deleting a photo on one side does not delete it on the other.
- Android may remove the location from photos that are shared from another app. Photos the Immich app backed up keep it.
- Immich 1.138 or newer is needed.
- Immich must have a certificate that Android trusts by default. Plain `http` works only for addresses inside a private network.

## Install

Download the APK from [Releases](https://github.com/bergercookie/share-gphotos-immich/releases). Every version is signed with the same key, so each installs over an older one. To go back to an older version, uninstall first.

**Bitwarden:** Android apps have their own address in password managers. Add this URI to your Immich login so it is offered right away:

```
androidapp://io.github.bergercookie.share_gphotos_immich
```

## Security

- Your Immich password is used once, to create an API key that can only read and add photos and albums. The app does not store the password.
- The key is encrypted with a key held by the Android Keystore. It is left out of backups.
- Google access is held by Google Play services. The app only receives short-lived tokens, and can only see and add to what it uploaded.
- The app follows no redirects, so credentials only go to the address you entered.
- Photos are copied to the app's private storage while they are on their way, then deleted. Photos handed to Google Photos are deleted after two days.

To report a vulnerability, use [a private report](https://github.com/bergercookie/share-gphotos-immich/security/advisories/new).

## Development

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.50.4, the Android SDK with `ANDROID_HOME` set, and [just](https://just.systems). Run `just` to list all tasks.

```bash
just app::setup
```

```bash
just app::check
```

The tests run the whole app against imitated Immich and Google services in `app/test/fakes.dart`. The design is described in [docs/design.md](docs/design.md).

| Folder | Content |
| --- | --- |
| `app/lib/data/` | Immich and Google clients, the upload queue, saved state |
| `app/lib/platform/` and `app/android/` | Sharing, Google sign-in and background uploads on Android |
| `app/lib/features/`, `ui/`, `theme/` | Screens, shared widgets, the look |

## Releases

Releases need the signing key as four repository secrets. Set them up once:

```bash
just android::keystore
```

```bash
just android::secrets
```

The first creates the key in `~/share-gphotos-immich-key`. **Back this folder up.** Without the key, installed apps can never be updated. The second stores it under *Settings → Secrets and variables → Actions* as:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Then every change to the app that lands on `master` becomes a release: the workflow raises the minor version of the latest tag (`v0.1.0` → `v0.2.0`), tests, builds and signs the APK, and publishes it under the new tag. Changes to documentation or tests alone do not.

For any other version, such as `v1.0.0`, push the tag yourself. It is built and published the same way, and counting continues from there.
