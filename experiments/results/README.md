# Results of the runs on 26 December 2026

| File | Holds |
|------|-------|
| `m1_runs.csv`, `m2_runs.csv`, `m3_runs.csv` | One row per run, made from the logs below. `valid` says whether the run counts |
| `m1_phone_log.csv`, `m2_phone_log.csv`, `m3_phone_log.csv` | The phone's log of the runs, one row per file |
| `m2_times.csv` | Time of each M2 run from start to end, hashing included |
| `m3_cuts.csv` | Every cut of the connection, trials included |
| `server_log.csv` | Every upload the edge node received, trials and warm-ups included |
| `m3_phone_log_trial_wrong_video.csv` | Five M3 trial runs with another video. Not counted |

M1 has 15 runs: 5 of the 9 planned settings, 3 repeats each. M2 has 15 valid runs
and one that lost its connection and was repeated. M3 has 10 runs, cut at about
54% of the video. Times are in UTC.
