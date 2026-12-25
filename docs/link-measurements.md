# Wi-Fi link measurements (U0)

**Status: NOT RUN — no Android device connected to adb.**

Real phone + real Mac required. Run these commands with the phone on the same Wi-Fi as the Mac, then fill in the table.

## Commands

**1. Wi-Fi band, link speed, RSSI (on phone):**
```
adb shell dumpsys wifi
```
Capture: `Link speed`, `RSSI`, `frequency` (2412–2484 = 2.4 GHz; 5180–5825 = 5 GHz; 5935–7115 = 6 GHz).

**2. Idle ping RTT + loss (60 s, Mac → phone):**
```
ping -c 60 -i 1 <phone-ip>
```
Capture min/avg/max RTT and packet loss %.

**3. RTT during 16 Mbps stream (Mac → phone):**
Start mirroring at 16 Mbps (quality `native`, highest available), then:
```
ping -c 60 -i 1 <phone-ip>
```
Capture min/avg/max RTT and loss %.

## Measurement table (fill in from real device)

| Metric | Value |
|--------|-------|
| Wi-Fi band | TBD |
| Link speed (Mbps) | TBD |
| RSSI (dBm) | TBD |
| Idle ping RTT min/avg/max (ms) | TBD / TBD / TBD |
| Idle packet loss (%) | TBD |
| RTT during 16 Mbps stream min/avg/max (ms) | TBD / TBD / TBD |
| Loss during stream (%) | TBD |

## Decision rule (UDP_DESIGN.md:19-20)

If band is **2.4 GHz** or idle RTT is **above 20 ms**, document it here — no transport will fix that.

## Soak / latency results (fill in after U1)

| Test | Result | Notes |
|------|--------|-------|
| ./matrix.sh wifi 10 | TBD | 10/10 Wi-Fi recovery, 0 crashes |
| ./matrix.sh kill | TBD | Phone/Mac kill recovery |
| ./matrix.sh soak 10 | TBD | 10-minute share, 0 crashes |
| Stopwatch-photo p50 (1080p 6 Mbps) | TBD ms | 30 samples |
| Stopwatch-photo p90 (1080p 6 Mbps) | TBD ms | 30 samples |
| Stopwatch-photo p50 (highest rate) | TBD ms | 30 samples |
| Stopwatch-photo p90 (highest rate) | TBD ms | 30 samples |

## Wi-Fi lock verification (fill in after U1)

| Test | Result |
|------|--------|
| dumpsys wifi shows lock held while sharing | TBD |
| dumpsys wifi shows lock held with game in foreground | TBD |
| Ping RTT with lock (avg) | TBD ms |
| Ping RTT without lock (avg) | TBD ms |
