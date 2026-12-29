#!/bin/bash

#sudo pacman -S --needed nvidia nvidia-utils cuda iproute2 util-linux sudo openrgb i2c-tools
#yay -S llama.cpp-cuda-bin

openrgb -d 0 -m Off || true
openrgb -d 1 -m Off || true

#sudo TERM=linux setterm --blank force --powerdown 1 < /dev/tty1 > /dev/tty1

#echo 0 | sudo tee /sys/class/graphics/fb0/blank > /dev/null
#sleep 0.5
#echo 1 | sudo tee /sys/class/graphics/fb0/blank > /dev/null


for dev in /sys/bus/usb/devices/[0-9]*-[0-9]*; do
    if [ -f "$dev/power/control" ]; then
        echo 0 | sudo tee "$dev/power/autosuspend_delay_ms" > /dev/null 2>&1
        echo auto | sudo tee "$dev/power/control" > /dev/null 2>&1
    fi
done

systemd-run --user --scope -p MemoryMax=20G -p MemorySwapMax=0 llama-server \
    -m models/Qwen4-35B-A3B-QUASAR-Q4_K_M-00001-of-00002.gguf \
    --mmproj models/Qwen4-35B-A3B-mmproj-Q8_0.gguf \
    --no-mmproj-offload \
    --host 0.0.0.0 --port 8080 \
    -c 262144 \
    -n 16384 \
    -ngl 99 \
    -ot "blk\.([3-9]|[1-3][0-9])\.ffn_.*_exps\.=CPU" \
    -fa on \
    -ctk q8_0 -ctv q8_0 \
    -ctxcp 8 -cms 8192 -cram 256 \
    --jinja \
    -t 6 \
    --no-context-shift \
    --no-reasoning-preserve \
    --temp 0.6 \
    --top-p 0.95 \
    --min-p 0.05 \
    --dry-multiplier 0.8 \
    --dry-base 1.75 \
    --dry-allowed-length 2 \
    --dry-penalty-last-n 4096 \
    -np 1
