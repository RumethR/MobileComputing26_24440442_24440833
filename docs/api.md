# API Contract v1

Author: Tihara Jayawickrama | Status: draft for review with Rumeth Randombage

Base URL: `http(s)://<edge-node-lan-ip>:5000`

## Conventions

- Hashes are SHA-256, lowercase hex, 64 characters.
- Timestamps are ISO 8601 in UTC.
- JSON responses use `Content-Type: application/json`.
- Header names are case-insensitive.
- Photo bytes are always the original file, never re-encoded.
- Filenames are treated as a base name only; any path is stripped by the server.

## Common headers

| Header | Required | Meaning |
|--------|----------|---------|
| `X-Request-Id` | Yes | Unique ID per request (UUID or similar); used to merge phone and server logs |
| `X-Pairing-Token` | Optional (stubbed in v0.1) | Shared secret set on both sides |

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

Check that the edge node is reachable.

Response `200`:
```json
{ "status": "ok", "version": "0.1", "tls": false }
```

### POST /v1/photos

Upload a whole photo in one request.

Headers: `X-Request-Id`, `X-Filename`, `X-Sha256`
Body: raw photo bytes.

| Status | Body |
|--------|------|
| 201 | `{ "bytes": 123456, "sha256": "<hex>", "verified": true, "duplicate": false }` |
| 200 | Same shape with `"duplicate": true`; the photo was already stored, nothing new written |
| 422 | `{ "error": "...", "code": "HASH_MISMATCH", "bytes": 123456, "sha256": "<actual hex>", "verified": false }` |

### GET /v1/manifest

Return the hashes of all photos the edge node already has, so the phone can skip them.

Response `200`:
```json
{ "count": 2, "hashes": ["<hex>", "<hex>"] }
```

### POST /v1/uploads

Start a chunked upload.

Headers: `X-Request-Id`
Body:
```json
{ "filename": "IMG_0001.JPG", "size": 8388608, "sha256": "<hex>", "chunkSize": 1048576 }
```

Response `201`:
```json
{ "uploadId": "a1b2c3", "nextOffset": 0 }
```

If the same filename, size and hash already has an unfinished upload, the server returns that upload's ID with its current `nextOffset` (this is how resume after an app restart works). If the photo is already stored, the response is `200` with `{ "duplicate": true }` and no upload is created.

### PUT /v1/uploads/{uploadId}/chunks?offset=N

Send one chunk. Chunks of a single upload must be sent in order.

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
request_id,upload_id,filename,bytes,started_utc,ended_utc,verified,tls
```

`upload_id` is empty for single-file uploads. The phone writes its own CSV with the same `request_id` values so the two can be merged.

## Open points for Analysis

1. Parallel uploads: one connection per file, chunks of one file in order (as written above).
2. Which files use `POST /v1/photos` and which use chunked upload (for example, a size threshold).
3. How the phone trusts the self-signed certificate on iOS 15 when TLS is on.
4. Whether the phone can read original photo bytes (with EXIF) from the library on iOS 15 without re-encoding.
