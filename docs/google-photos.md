# Let the app fill Google Photos albums

Skip this if you only use albums you already have in Google Photos.

Google allows uploads only from an app that is registered in a Google Cloud project. Create your own project once. It is free and needs no billing account.

1. Open the [Google Cloud console](https://console.cloud.google.com/projectcreate) and create a project.
2. Enable the [Photos Library API](https://console.cloud.google.com/apis/library/photoslibrary.googleapis.com) for it.
3. Open [Google Auth Platform](https://console.cloud.google.com/auth/overview) and choose **Get started**. Enter any app name and your email address, and choose **External** as the audience.
4. Under **Audience**, choose **Publish app**, so that the status is *In production*. If it stays in *Testing*, Google ends the access after seven days.
5. Under **Clients**, create a client of the type **Android**. In the app, open *Settings → Google Photos → Connect* and copy the two values shown there:
   - **Package name**
   - **SHA-1 certificate fingerprint**
6. Wait a few minutes, then tap **Connect Google Photos** in the app and choose your account.

Google warns that it has not verified the app. That is expected, because it is your own project. Choose **Advanced**, then continue, and allow both Google Photos items.

There is no client ID or secret to copy: Google recognises the app by its package name and signing key. If you build the app yourself with another key, its fingerprint differs and needs its own client.

## If it does not connect

- **“Google does not know this app”**: the package name or fingerprint does not match, or the client is only minutes old.
- **“Google refused access”**: check that the Photos Library API is enabled in the same project.
- **It worked for a week and then stopped**: the app is still in *Testing*, see step 4.
