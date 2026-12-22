#!/bin/bash

sudo pacman -S --needed nvidia nvidia-utils cuda iproute2 util-linux sudo openrgb i2c-tools
yay -S llama.cpp-cuda-bin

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

if [[ $1 == "mmproj" ]]; then
	systemd-run --user --scope -p MemoryMax=20G -p MemorySwapMax=0 llama-server \
		-m Qwen4-35B-A3B-UD-IQ3_XXS-00001-of-00002.gguf \
		--mmproj Qwen4-35B-A3B-mmproj-Q8_0.gguf \
		--host 0.0.0.0 --port 8080 \
		-c 200000 \
		-ngl 99 \
		-ot "blk\.([2-9]|[1-3][0-9])\.ffn_.*_exps\.=CPU" \
		-fa on \
		-ctk q8_0 -ctv q8_0 \
		-ctxcp 24 -cms 4096 -cram 1024 \
		--jinja \
		-t 6 \
		--no-context-shift \
		-np 1
elif [[ $1 == "q4" ]]; then
	systemd-run --user --scope -p MemoryMax=20G -p MemorySwapMax=0 llama-server \
		-m Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf \
		--host 0.0.0.0 --port 8080 \
		-c 131072 \
		-ngl 99 \
		-ot "blk\.([8-9]|[1-3][0-9])\.ffn_.*_exps\.=CPU" \
		-fa on \
		-ctk q8_0 -ctv q8_0 \
		-ctxcp 8 -cms 8192 -cram 256 \
		--jinja \
		-t 6 \
		--no-context-shift \
  		--no-reasoning-preserve \
		-np 1
else
	systemd-run --user --scope -p MemoryMax=20G -p MemorySwapMax=0 llama-server \
		-m Qwen4-35B-A3B-UD-IQ3_XXS-00001-of-00002.gguf \
		--host 0.0.0.0 --port 8080 \
		-c 200000 \
		-ngl 99 \
		-ot "blk\.([6-9]|[1-3][0-9])\.ffn_.*_exps\.=CPU" \
		-fa on \
		-ctk q8_0 -ctv q8_0 \
		-ctxcp 24 -cms 4096 -cram 1024 \
		--jinja \
		-t 6 \
		--no-context-shift \
		-np 1
fi
