# Architecture

Author: Tihara Jayawickrama | Status: draft for review with Rumeth Randombage

## Overview

```
 iPhone (iOS 15+)                 Edge node (desktop)                 Cloud
+-------------------+  HTTP/TLS  +------------------------+  HTTPS  +----------------+
| Flutter mobile    | ---------> | Flutter desktop        | ------> | Google Photos  |
| client            |   (LAN)    | edge node              |         | Library API    |
|                   |            |                        |         +----------------+
| - read photo lib  |            | - HTTP server          |
| - SHA-256 hashes  |            | - chunk assembly       |
| - chunked upload  |            | - integrity check      |
| - resume          |            | - dedup index          |
| - metrics         |            | - metrics CSV log      |
+-------------------+            | - Google Photos stage  |
                                 +------------------------+
                                            |
                                            v
                                   storage/ (original files)
```

Both clients live in one Flutter project (`mobile_app/`), with one entry point each: `lib/main_mobile.dart` (imports `lib/mobile/`) and `lib/main_desktop.dart` (imports `lib/desktop/`). Code shared by both sides lives in `lib/core/`. The two sides never import each other, so each build compiles only its own Dart code; `test/entry_point_isolation_test.dart` guards this. There is no `lib/main.dart`, so every `flutter run`/`flutter build` must pass `-t`.

**Media types.** The app transfers both photos and videos. In these docs, "photo" means any media file (photo or video) unless a sentence says otherwise. Large videos are the main reason for chunked, resumable upload.

## Components

### Mobile client 

| Component | Responsibility |
|-----------|----------------|
| Photo library access | Ask permission, list photo and video assets, read original bytes |
| Hasher | SHA-256 of each photo or video, streamed so large videos are not loaded into memory |
| Uploader | Single-file and chunked upload, resume from the server's next offset, 1/2/4 parallel files |
| Sync planner | Fetch the manifest and skip photos the edge node already has |
| Security option | Pairing token and TLS on/off |
| Metrics | Timings, CPU, memory, energy; CSV output |
| Transfer settings | Sheet behind a gear icon in the header: upload mode (Auto / Always whole / Always chunked), chunk size (256 KB / 1 MB / 4 MB), parallel files (1 / 2 / 4). Saved with `shared_preferences`. Used to run experiments without rebuilding the app |

### Edge node 

| Component | Responsibility |
|-----------|----------------|
| HTTP server | Implements the API in `api.md`; binds to all interfaces on port 5000 |
| Receiver | Streams request bodies to `.part` files while hashing |
| Integrity check | Compares received SHA-256 with the `X-Sha256` value; moves the file into place only if they match |
| Chunk manager | Tracks the next expected offset per upload; assembles chunks into the final file |
| Dedup index | Maps SHA-256 to stored file; serves the manifest |
| TLS | Self-signed certificate, on/off switch |
| Metrics log | One CSV row per transfer in `server_log.csv` |
| Google Photos stage | OAuth desktop flow; upload bytes, then create media items; retry with backoff |
| Desktop UI | Start/stop, LAN address, storage folder |

### Shared (`lib/core/`)

Endpoint paths, header names, constants and data models, so both sides use the same contract.

## Data flow

1. The phone lists its photos and computes SHA-256 for each.
2. The phone calls `GET /v1/manifest` and removes photos whose hash the edge node already has.
3. For each remaining photo the phone uploads either:
   - the whole file with `POST /v1/photos` (files below a size threshold, see `api.md` open point 2), or
   - chunks (large files, which includes most videos) with `POST /v1/uploads`, `PUT .../chunks`, then `POST .../complete`.
4. The edge node streams bytes to `<id>.part`, hashes them, and on a hash match renames the file into `storage/` and adds it to the dedup index.
5. After a successful receive, the edge node adds the photo to the Google Photos queue. The queue worker uploads the bytes to get an upload token, then creates the media item. Failures retry with exponential backoff; the photo stays safely in `storage/` meanwhile.
6. If the connection drops, the phone calls `GET /v1/uploads/{id}/status` and resumes from `nextOffset`.

## Design decisions

- Original bytes are stored untouched, so EXIF date and GPS (photos) and the creation date and location in the video container (videos) are preserved. The phone must send original files, not re-encoded or transcoded versions.
- Parallel connections means several files uploading at once. Chunks within one file are sent in order.
- Files are written as `.part` and renamed only after verification, so a cut transfer never leaves a file that looks complete.
- The Google Photos stage runs after receipt and independently of the phone transfer, but it shares the network and the disk. It is therefore off by default and must stay off during experiment runs.
- Upload mode, chunk size and parallel files are settings on the phone, not fixed in code. Auto sends files below 8 MB whole and larger files in chunks; Always whole and Always chunked force one path for experiments ("Always whole" is the no-resume comparison for M3). Only the phone has these settings: the edge node accepts both upload paths and logs what it receives. The settings sheet is a plain functional screen and is not part of the UI design.
- Every phone log row records the settings in use, so a run made with the wrong settings can be spotted in the results.
- Pairing is a 6-digit code sent in a header. The desktop generates and shows it, and every request except the health check needs it.

## Security

- Optional TLS with a self-signed certificate. The iPhone must be set to trust the certificate. iOS 15 supports TLS 1.2, so TLS 1.3 must not be required.
- A pairing code on every request except the health check.
- Google OAuth client secrets and tokens stay out of the repo (see `.gitignore`). Setup and storage: `google_photos.md`.

## Assumptions to confirm

- Whether date and location appear on items uploaded to Google Photos. Google's upload guide does not say, so it must be tried with a real account.
- Whether the Flutter picker on iOS returns original videos or transcodes them (for example to H.264 MP4). A transcoded video has a different hash and size from the library original, which breaks deduplication across syncs.
- Google Photos accepts photos up to 200 MB and videos up to 20 GB (checked 2026-12-26). Not yet tried with a large video.
- Flutter's minimum supported iOS version must be at or below 15.0 for the chosen Flutter release.
- Xcode must still provide an iOS 15 simulator runtime. No physical iOS device is available, so the mobile client is tested in the Xcode iOS Simulator. Phone-side performance figures reflect the simulator host, not an older iPhone (see `research_question.md`, Limitations).
