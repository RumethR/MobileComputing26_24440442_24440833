# Research Question and Measures

Author: Tihara Jayawickrama | Status: draft for review with Rumeth Randombage

## Context

Older iPhones (for example iPhone 6s/7 on iOS 15) can no longer install the current Google Photos app, so their owners cannot back up photos and videos to Google Photos. This project builds a Flutter mobile client (iOS 15+) that sends photos and videos over Wi-Fi to a desktop edge node. The edge node then uploads them to Google Photos. Mobile and desktop clients share one Flutter codebase.

No physical iOS device was available to the team. The mobile client is developed and tested in the Xcode iOS Simulator (see Test environment and Limitations).

## Research question

**How do chunk size, number of parallel connections, resumable transfer, deduplication and TLS affect the transfer time and reliability of backing up photos and videos from an iOS 15 client to a desktop edge node over a local Wi-Fi network?**

### Sub-questions

1. Which combination of chunk size and parallel connections gives the highest throughput?
2. How much time and data does deduplication save on a repeat sync?
3. How quickly, and at what data cost, does a transfer recover after the connection is cut?
4. What overhead does TLS add in time, CPU and bytes on the wire?
5. How much CPU and memory does the client use during a sync (measured on the simulator host, see Limitations)?

## Objectives

- O1. Build a mobile client and an edge node that transfer photos and videos intact, with date and location metadata preserved (EXIF for photos, container metadata for videos).
- O2. Support chunked, resumable upload and hash-based deduplication.
- O3. Support an optional TLS mode and a pairing token.
- O4. Forward received photos from the edge node to Google Photos.
- O5. Measure the five measures below and explain the results.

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
| M4 | Security overhead of TLS: time, CPU, bytes on the wire | seconds, %, bytes | Client profiler, Wireshark | 4 | Bytes on the wire fully valid; time and CPU reflect the simulator host |
| M5 | Client resource use during sync: CPU, memory | %, MB | Xcode Instruments | 5 | Simulator host values only; not representative of an iPhone |

Energy use is not measured, because the simulator does not provide it. If a physical iOS device becomes available, energy can be added to M5.

## Experimental variables

| Variable | Values |
|----------|--------|
| Chunk size | to be fixed in pilot run (for example 256 KB, 1 MB, 4 MB) |
| Parallel connections | 1, 2, 4 |
| TLS | on, off |
| Media set | 50, 200 and 500 photos with EXIF; plus a video set of several hundred MB in total (exact files fixed in the pilot run) |
| Connection cut | Wi-Fi off or Network Link Conditioner on the simulator host |

## Reported measures (agreed scope)

Status: proposed 2026-12-15 by Rumeth Randombage, for review with Tihara Jayawickrama.

The spec asks for at least two measured characteristics, explained well. Running every measure above, for every variable, 5 times each, is more runs than we can analyse properly. So the report focuses on the measures below. The others stay in the Measures table, but we measure them only if time allows.

| Priority | Measure | Question it answers | Experiment |
|----------|---------|---------------------|------------|
| Primary | M1: throughput and total transfer time vs chunk size and parallel connections | Sub-question 1 | Chunk size {256 KB, 1 MB, 4 MB} × parallel connections {1, 2, 4}, fixed media set that includes large videos, 5 runs each (45 runs) |
| Primary | M3: resume after a connection cut | Sub-question 3 | Cut the connection partway through a large file (a video); record time until the transfer resumes and bytes sent twice; compare resume against restarting the file from zero |
| Secondary | M2: deduplication on a repeat sync | Sub-question 2 | First sync vs repeat sync of the same set (and a set with about half the photos already stored); record photos skipped, bytes sent and sync time |
| Optional | M4 (TLS overhead), M5 (client CPU and memory) | Sub-questions 4 and 5 | Only if time allows after the above |

Why these:

- **M1** is where the design choices (chunk size, parallel connections) directly change performance, and the result needs explaining: per-request overhead against Wi-Fi contention and disk writes.
- **M3** tests the main reliability feature: chunked, resumable upload. Bytes sent twice is measured on the server, so it is fully valid even on a simulator or emulator.
- **M2** is cheap once the manifest endpoint exists, and its main result (bytes and photos skipped) does not depend on device hardware.

## Method

- Configurations are set on the phone in the Transfer settings sheet (upload mode, chunk size, parallel files), so no rebuild is needed between runs. M1 uses Always chunked. M3 compares Always chunked (resume) against Always whole (restart from zero).
- Every configuration runs 5 times.
- Raw results are saved as CSV in `experiments/results/`. Every phone log row carries the settings in use (`mode`, `chunk_size`, `parallel`; see `api.md`, Phone metrics log), so rows from a wrongly configured run can be found and removed.
- Phone-side and server-side logs are merged by request ID.
- Results are reported as mean and spread per configuration.
- Conclusions rely on server-side measures and on relative comparisons between configurations, which do not depend on phone hardware.

## Limitations

- **No physical iOS device.** The mobile client was developed and tested in the Xcode iOS Simulator. Client-side measurements (CPU, memory, throughput) therefore reflect the host Mac and its network connection, not an iPhone 6s/7-class device, and energy use could not be measured. Server-side measures (bytes received, bytes re-sent, resume behaviour, integrity) and relative comparisons between configurations remain valid, but absolute performance on a real older iPhone is not claimed.
- **Simulator photo library.** The simulator's library is not a real camera roll. Metadata preservation is checked with test photos and videos added to the simulator, and not with files captured by a real iPhone camera.
- **Local Wi-Fi only.** No internet-path or mobile-data testing.
- **Environment dependence.** Results depend on the Wi-Fi router, the Mac and the desktop machine.
- **Google Photos upload excluded.** Its time depends on Google's service and the internet connection, so it is not part of the transfer measures.
