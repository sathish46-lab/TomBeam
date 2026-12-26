# Wi-Fi Link Measurements (Real Device Test)

**Test date:** 2026-12-26  
**Phone:** Nothing Phone (2a) Plus, IP 192.168.1.3  
**Mac:** macOS Apple Silicon, IP 192.168.1.2  
**Connection:** Wi-Fi only (no adb reverse tunnels)

## Link information (from `adb shell dumpsys wifi`)

| Field | Value |
|-------|-------|
| SSID | TOMNET |
| BSSID | 8c:c7:c3:a7:4a:29 |
| Band | 2.4 GHz (Frequency: 2412 MHz) |
| Wi-Fi standard | 11n |
| Link speed | 135 Mbps |
| RSSI | -32 dBm |
| Max supported Tx link speed | 300 Mbps |
| Max supported Rx link speed | 300 Mbps |
| Supplicant state | COMPLETED |
| Security | WPA2-PSK |

## Idle ping (Mac → phone, phone screen on, no sharing)

```
100 packets transmitted, 100 packets received, 0.0% packet loss
round-trip min/avg/max/stddev = 7.224/14.111/81.089/10.947 ms
```

| Metric | Value |
|--------|-------|
| Packets transmitted | 100 |
| Packets received | 100 |
| Packet loss | 0.0% |
| RTT min | 7.224 ms |
| RTT avg | 14.111 ms |
| RTT max | 81.089 ms |
| RTT stddev | 10.947 ms |

## Ping during sharing with moving content (swipe loop background)

```
100 packets transmitted, 94 packets received, 6.0% packet loss
round-trip min/avg/max/stddev = 6.623/13.622/54.614/12.691 ms
```

| Metric | Value |
|--------|-------|
| Packets transmitted | 100 |
| Packets received | 94 |
| Packet loss | 6.0% |
| RTT min | 6.623 ms |
| RTT avg | 13.622 ms |
| RTT max | 54.614 ms |
| RTT stddev | 12.691 ms |

## Difference analysis

| Metric | Idle | During sharing | Difference |
|--------|------|----------------|------------|
| Packet loss | 0.0% | 6.0% | +6.0% loss |
| RTT avg | 14.11 ms | 13.62 ms | -0.49 ms |
| RTT max | 81.09 ms | 54.61 ms | -26.48 ms |
| RTT stddev | 10.95 ms | 12.69 ms | +1.74 ms |

**Explanation:** During screen sharing with moving content, packet loss increases from 0% to 6%. This is consistent with a congested 2.4 GHz Wi-Fi link (135 Mbps link speed, RSSI -32 dBm) carrying both screen mirroring video traffic and background traffic. The average RTT is essentially unchanged (14.1 ms vs 13.6 ms), but the max RTT improves during sharing (81 ms → 55 ms), likely because the idle test captured a transient spike. The 6% packet loss during sharing directly contributes to higher end-to-end latency as TCP retransmits lost media packets, causing head-of-line blocking on the media stream. The 2.4 GHz band with only 135 Mbps link speed is marginal for sustained 4–8 Mbps mirroring; 5 GHz would likely perform better.

**UDP_DESIGN.md gate (Section 20):** Idle RTT avg is 14.1 ms, which is below the 20 ms threshold. Band is 2.4 GHz — the design notes "If the band is 2.4 GHz or RTT is above 20 ms idle, say so: no transport will fix that." The 2.4 GHz band is a limiting factor regardless of transport choice.
