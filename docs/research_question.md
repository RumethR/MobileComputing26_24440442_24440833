# Research Question and Measures

Author: Tihara Jayawickrama | Status: draft for review with Rumeth Randombage

## Context

Older iPhones (for example iPhone 6s/7 on iOS 15) can no longer install the current Google Photos app, so their owners cannot back up photos and videos to Google Photos. This project builds a Flutter mobile client (iOS 15+) that sends photos and videos over Wi-Fi to a desktop edge node. The edge node then uploads them to Google Photos. Mobile and desktop clients share one Flutter codebase.

No physical iOS device was available to the team. The mobile client is developed and tested in the Xcode iOS Simulator (see Test environment and Limitations).

## Research question

**How do chunk size, number of parallel connections, resumable transfer and deduplication affect the transfer time and reliability of backing up photos and videos from an iOS 15 client to a desktop edge node over a local Wi-Fi network?**

### Sub-questions

1. Which combination of chunk size and parallel connections gives the highest throughput?
2. How much time and data does deduplication save on a repeat sync?
3. How quickly, and at what data cost, does a transfer recover after the connection is cut?

## Objectives

- O1. Build a mobile client and an edge node that transfer photos and videos intact, with date and location metadata preserved (EXIF for photos, container metadata for videos).
- O2. Support chunked, resumable upload and hash-based deduplication.
- O3. Protect the edge node with a pairing code.
- O4. Forward received photos from the edge node to Google Photos.
- O5. Measure the three measures below and explain the results.

## Test environment

| Item | Setting |
|------|---------|
| Mobile client | Flutter app running in the Xcode iOS Simulator (iOS 15 runtime) |
| Edge node | Flutter desktop app on a Windows machine |
| Network | Same Wi-Fi LAN; the Mac running the simulator and the edge node are separate machines |
| Physical iOS device | Not available |

## Measures

| ID | Measure | Unit | Collected by | Experiment | Validity |
|----|---------|------|--------------|------------|----------|
| M1 | Throughput and total transfer time | MB/s, seconds | Phone and server logs | 1 | Relative comparisons valid; absolute values reflect the simulator host |
| M2 | Sync time and bytes sent, first sync vs repeat sync (deduplication) | seconds, MB, files skipped | Phone and server logs | 2 | Bytes and photos skipped fully valid; times relative |
| M3 | Resume time and bytes re-sent after a connection cut | seconds, bytes | Phone log, server log | 3 | Bytes re-sent fully valid; resume time relative |

Energy use is not measured, because the simulator does not provide it.

## Experimental variables

| Variable | Values |
|----------|--------|
| Chunk size | 256 KB, 1 MB, 4 MB |
| Parallel connections | 1, 2, 4 |
| Photos already stored on the edge node | none, half, all |
| Connection cut | Firewall rule on the edge node that blocks the connection for about 20 seconds, at about 54% of the file; chunked and whole-file upload |

Media sets: 4 MOV videos (211.5 MB) for M1, 38 photos (JPEG and HEIC, 119.3 MB) for M2 and 1 MOV video (54.1 MB) for M3.

## Experiments

The spec asks for at least two measured characteristics, explained well. The experiments below were run on 26 December 2026. The results are in `experiments/results/`.

| Priority | Measure | Question it answers | Experiment |
|----------|---------|---------------------|------------|
| Primary | M1: throughput and total transfer time vs chunk size and parallel connections | Sub-question 1 | Five combinations: 256 KB with 1 and 4 connections, 1 MB with 2 connections, 4 MB with 1 and 4 connections. Same 4 videos, 3 runs each (15 runs) |
| Primary | M3: resume after a connection cut | Sub-question 3 | Cut the connection partway through a video; record time until the transfer resumes and bytes sent twice; compare resume against restarting the file from zero. 1 MB chunks, 1 connection, 5 runs each (10 runs) |
| Secondary | M2: deduplication on a repeat sync | Sub-question 2 | First sync vs repeat sync of the same 38 photos, and a sync with half of them already stored; record photos skipped, bytes sent and sync time. 1 MB chunks, 1 connection, 5 runs each (15 runs) |

Why these:

- **M1** is where the design choices (chunk size, parallel connections) directly change performance, and the result needs explaining: per-request overhead against Wi-Fi contention and disk writes.
- **M3** tests the main reliability feature: chunked, resumable upload. Bytes sent twice is measured on the server, so it is fully valid even on a simulator or emulator.
- **M2** is cheap once the manifest endpoint exists, and its main result (bytes and photos skipped) does not depend on device hardware.

## Method

- An experiment version of the phone app (branch `evaluation-metrics`) did the runs automatically. It set the upload mode, chunk size and parallel files for each run. M1 uses Always chunked. M3 compares Always chunked (resume) against Always whole (restart from zero).
- M1 has 3 runs of each configuration. M2 and M3 have 5.
- Raw results are saved as CSV in `experiments/results/`. Every phone log row carries the settings in use (`mode`, `chunk_size`, `parallel`; see `api.md`, Phone metrics log), so rows from a wrongly configured run can be found and removed.
- Phone-side and server-side logs are merged by request ID.
- Results are reported as mean and spread per configuration.
- Conclusions rely on server-side measures and on relative comparisons between configurations, which do not depend on phone hardware.

## Limitations

- **No physical iOS device.** The mobile client was developed and tested in the Xcode iOS Simulator. Client-side measurements (times and throughput) therefore reflect the host Mac and its network connection, not an iPhone 6s/7-class device, and energy use could not be measured. Server-side measures (bytes received, bytes re-sent, resume behaviour, integrity) and relative comparisons between configurations remain valid, but absolute performance on a real older iPhone is not claimed.
- **Simulator photo library.** The simulator's library is not a real camera roll. The runs used photos and videos added to the simulator. Every file in the valid runs arrived with the correct hash, but the metadata was not checked separately.
- **Few combinations.** M1 compares five combinations of chunk size and connections, with 3 runs each. Another combination could be faster.
- **Local Wi-Fi only.** No internet-path or mobile-data testing.
- **Environment dependence.** Results depend on the Wi-Fi router, the Mac and the desktop machine.
- **Google Photos upload excluded.** Its time depends on Google's service and the internet connection, so it is not part of the transfer measures.
