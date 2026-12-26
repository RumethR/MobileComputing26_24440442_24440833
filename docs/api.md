# API Contract v1

Author: Tihara Jayawickrama | Status: draft for review with Rumeth Randombage

Base URL: `http(s)://<edge-node-lan-ip>:5000`

## Conventions

- Hashes are SHA-256, lowercase hex, 64 characters.
- Timestamps are ISO 8601 in UTC.
- JSON responses use `Content-Type: application/json`.
- Header names are case-insensitive.
- "Photo" in this contract means any media file, photo or video. File bytes are always the original file, never re-encoded or transcoded.
- Filenames are treated as a base name only; any path is stripped by the server.

## Common headers

| Header | Required | Meaning |
|--------|----------|---------|
| `X-Request-Id` | Yes | Unique ID per request (UUID or similar); used to merge phone and server logs |
| `X-Pairing-Token` | Yes, except on `GET /v1/health` | 6-digit code shown on the desktop and typed on the phone |

## TLS

The edge node uses a self-signed certificate that it creates once and keeps. The desktop shows its fingerprint: SHA-256 of the DER certificate, as lowercase hex. The phone must compare the fingerprint of the certificate it receives with the one it trusts, and must do so before it sends the pairing code.

TLS is switched on separately on each side, and both must match. The phone never falls back to `http://` by itself, because an attacker could then switch encryption off. On the first connection the phone reads the certificate, shows its fingerprint and sends nothing until the user has compared it with the desktop and trusts it. It then remembers that one certificate and refuses every other during the handshake. If the certificate changes, the user is asked again. Certificate authorities and the host name are not checked.

## Error format

```json
{ "error": "human readable message", "code": "HASH_MISMATCH" }
```

| Status | Code | Meaning |
|--------|------|---------|
| 400 | `BAD_REQUEST` | Missing or invalid header or field |
| 401 | `UNAUTHORIZED` | Pairing token missing or wrong |
| 404 | `NOT_FOUND` | Unknown path or upload ID |
| 409 | `OFFSET_MISMATCH` | Chunk offset is not the expected next offset; response includes `nextOffset` |
| 422 | `HASH_MISMATCH` | Received bytes do not match the supplied SHA-256 |
| 500 | `SERVER_ERROR` | Unexpected failure |

## Endpoints

### GET /v1/health

Check that the edge node is reachable. It needs no pairing code, so the connect screen then asks for the status of an upload called `none`: 404 means the code is right, 401 means it is wrong.

Response `200`:
```json
{ "status": "ok", "version": "0.1", "tls": false }
```
`tls` is `true` when the edge node runs with TLS. It uses the same port either way, so the phone must use `https://` when TLS is on and `http://` when it is off.

### POST /v1/photos

Upload a whole photo or video in one request. The path is still `/v1/photos`, but it accepts any media file. Meant for small files; large files (most videos) use the chunked upload below, so a dropped connection does not restart the whole file.

Headers: `X-Request-Id`, `X-Filename` (percent-encoded, because a header cannot hold every character), `X-Sha256`
Body: raw file bytes.

| Status | Body |
|--------|------|
| 201 | `{ "bytes": 123456, "sha256": "<hex>", "verified": true, "duplicate": false }` |
| 200 | Same shape with `"duplicate": true`; the photo was already stored, nothing new written. The answer comes after the whole body, so a phone saves bytes by asking for the manifest first |
| 422 | `{ "error": "...", "code": "HASH_MISMATCH", "bytes": 123456, "sha256": "<actual hex>", "verified": false }` |

### GET /v1/manifest

Return the hashes of all photos the edge node already has, so the phone can skip them. A photo that was deleted from the storage folder by hand is left out, so the phone sends it again.

Response `200`:
```json
{ "count": 2, "hashes": ["<hex>", "<hex>"] }
```

### POST /v1/uploads

Start a chunked upload.

Headers: `X-Request-Id`
Body:
```json
{ "filename": "IMG_0001.JPG", "fileSize": 8388608, "sha256": "<hex>", "chunkSize": 1048576 }
```

Response `201`:
```json
{ "uploadId": "a1b2c3", "nextOffset": 0 }
```

If the same filename, size and hash already has an unfinished upload, the server returns that upload's ID with its current `nextOffset` (this is how resume after an app restart works). If the photo is already stored, the response is `200` with `{ "duplicate": true }` and no upload is created.

### PUT /v1/uploads/{uploadId}/chunks?offset=N

Send one chunk of at most 16 MB. Chunks of a single upload must be sent in order. If the connection is cut inside a chunk, the edge node keeps the part that arrived, so `nextOffset` can point into the middle of a chunk.

Headers: `X-Request-Id`
Body: raw chunk bytes.

| Status | Body |
|--------|------|
| 200 | `{ "nextOffset": 2097152 }` |
| 409 | `{ "code": "OFFSET_MISMATCH", "nextOffset": 1048576 }` (the client resumes from this offset) |
| 404 | Unknown `uploadId` |

### GET /v1/uploads/{uploadId}/status

Ask where a transfer stands, used to resume after a cut connection.

Response `200`:
```json
{ "uploadId": "a1b2c3", "size": 8388608, "nextOffset": 3145728, "state": "in_progress" }
```
`state` is one of `in_progress`, `complete`, `failed`.

### POST /v1/uploads/{uploadId}/complete

Finish the upload. The server assembles the chunks, verifies the SHA-256 supplied at the start, and stores the file.

| Status | Body |
|--------|------|
| 201 | `{ "bytes": 8388608, "sha256": "<hex>", "verified": true }` |
| 409 | `{ "code": "OFFSET_MISMATCH", "nextOffset": ... }` if not all bytes have arrived |
| 422 | `{ "code": "HASH_MISMATCH", "verified": false }` |

## Server metrics log

The edge node appends one row per completed or failed transfer to `server_log.csv`:

```
request_id,upload_id,filename,bytes,chunk_size,started_utc,ended_utc,verified,tls,bytes_received
```

`upload_id` and `chunk_size` are empty for single-file uploads (`POST /v1/photos`), so the row also shows which upload path was used. `chunk_size` comes from the `POST /v1/uploads` body.

`bytes_received` is every byte that arrived, counting repeats, so `bytes_received - bytes` is the bytes sent twice (M3), measured on the edge node. For a whole-file upload it equals `bytes`, and every attempt has its own row. The re-sent bytes for Always whole are therefore the sum of `bytes_received` over all rows of one `request_id`, minus the file size.

## Phone metrics log

The phone appends one row per file to its own `client_log.csv`, using the same `request_id` values so the two logs can be merged:

```
request_id,filename,bytes,mode,chunk_size,parallel,started_utc,ended_utc,result,bytes_sent,retries,cut_utc,resumed_utc
```

| Column | Meaning |
|--------|---------|
| `mode` | Upload mode setting in use: `auto`, `whole` or `chunked` |
| `chunk_size` | Chunk size setting in bytes (empty if this file was sent whole) |
| `parallel` | Files sent at the same time (1, 2 or 4) |
| `result` | `ok`, `duplicate`, `hash_mismatch` or `failed` |
| `bytes_sent` | Bytes actually sent for this file, including anything sent again after a resume or restart. This counts bytes handed to the network, so after a cut it can be slightly higher than what arrived. `bytes_sent - bytes` is the bytes sent twice (M3) |
| `retries` | How often the connection was lost and tried again |
| `cut_utc` | When the phone noticed the first cut (up to 8 seconds after it happened) |
| `resumed_utc` | When the first byte went out after that cut |

## Open points for Analysis

1. Parallel uploads: one connection per file, chunks of one file in order (as written above).
2. Which files use `POST /v1/photos` and which use chunked upload. Proposal: a phone setting (see `architecture.md`, Transfer settings). In Auto, send whole below 8 MB and in chunks at 8 MB and above, which puts most videos on the chunked path. Always whole and Always chunked force one path; M1 uses Always chunked so chunk sizes can be compared.
3. How the phone trusts the self-signed certificate on iOS 15 when TLS is on. Settled: the user compares its fingerprint once (see TLS).
4. Whether the phone can read original bytes from the library on iOS 15 without re-encoding: photos with EXIF, and videos without transcoding.
