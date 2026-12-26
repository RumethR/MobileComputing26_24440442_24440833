# Google Photos

The desktop app signs in to Google so that the edge node can add received photos
to Google Photos.

## Set up Google Cloud (once)

1. Create a project at <https://console.cloud.google.com> and enable the
   **Photos Library API**.
2. Set up the OAuth consent screen: user type **External**, status **Testing**.
   Add the Google accounts that will be used as test users.
3. Add one scope: `https://www.googleapis.com/auth/photoslibrary.appendonly`. It
   can only add items, not read the library.
4. Create an OAuth client of the type **Desktop app** and download its JSON file.
   Never commit this file. `.gitignore` covers its usual name,
   `client_secret*.json`.

## Sign in

In the desktop app, under **Google Photos**, choose the JSON file and then
**Sign in to Google**. The browser opens. Google shows a warning that the app is
not verified, which is expected in Testing.

While the project is in Testing, Google ends the sign-in after 7 days. Sign in
again shortly before a demo.

## Send photos

Under **Storage location**, turn on **Sync new media to Google Photos** while the server is stopped. It is
off by default.

- **Keep it off during experiment runs.** The uploads would use the same network
  and disk as the transfers being measured.
- Only photos received while it is on are sent. Photos the edge node already had
  are not sent later, because the phone skips them.
- The panel shows how many photos are waiting or failed. Waiting photos are tried
  again by themselves, and at once after a sign-in.
- Stopping the server breaks off an upload. It starts again next time.
- **Delete received photos** also drops the photos that are still waiting.

## How it works

- `EdgeServer.onStored` adds each new photo to `CloudQueue`, for whole and
  chunked uploads alike. A duplicate is not added.
- The waiting list is `google_photos_queue.json`, next to the storage folder.
- OAuth for desktop apps, with PKCE and a `state` check. The answer comes to
  `127.0.0.1` on a free port that is open only during the sign-in.
- The app keeps `client_secret.json` and `token.json` in its own data folder, in
  `google/`, never in the storage folder. They are plain files, protected only by
  the computer's user account. **Sign out** deletes the token and revokes it.
- `GoogleSignIn.accessToken` renews the access token when needed. If Google
  refuses the saved sign-in, the panel asks for a new one. This counts as a
  temporary error, so waiting files are not given up.

Read on 2026-12-26:
[desktop apps](https://developers.google.com/identity/protocols/oauth2/native-app),
[token expiry](https://developers.google.com/identity/protocols/oauth2),
[Photos scopes](https://developers.google.com/photos/overview/authorization).
