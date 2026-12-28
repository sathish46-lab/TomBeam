#!/usr/bin/env bash
L=$(adb shell dumpsys SurfaceFlinger --list | tr -d '\r' | grep -i 'SurfaceView.*freefire' | head -1)
[ -n "$L" ] || { echo "game not found: is Free Fire running?"; exit 1; }
adb shell "dumpsys SurfaceFlinger --latency '$L'" | tr -d '\r' | \
 awk 'NR>1 && $2>0 && $2<9e18 {if(!f)f=$2; l=$2; n++} END{if(n>1) printf "%.1f fps\n",(n-1)/((l-f)/1e9); else print "no data"}'
