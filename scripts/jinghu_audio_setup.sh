#!/usr/bin/env bash
# Xiaomi Pad 7 Ultra (jinghu / XRING O1) 8-Speaker ALSA init by ayyy
# 4x CS35L43 Woofers (WUL/WUR/WDL/WDR) + 4x CS35L45 Tweeters (TUL/TUR/TDL/TDR) on XR_TDM7_RX
set -u

for m in xring_audio_hw_soc xring_audio_hw_third xring_audio_asoc; do
  modprobe "$m" 2>/dev/null || true
done

for _ in $(seq 1 30); do
  if [ -e /proc/asound/cards ] && grep -q "xr-snd-card" /proc/asound/cards; then
    break
  fi
  sleep 0.2
done

# Keep ADSP powered to prevent adsp_poweroff crash after stream close
if [ -w /sys/kernel/debug/audio_debug/adsp_vote_cfg ]; then
  echo 0 > /sys/kernel/debug/audio_debug/adsp_vote_cfg 2>/dev/null || true
fi
if [ -w /sys/kernel/debug/audio_debug/audio_dsp_power ]; then
  echo 1 > /sys/kernel/debug/audio_debug/audio_dsp_power 2>/dev/null || true
fi

CARD=$(awk '/xr-snd-card/ {gsub(/\[|\]/,"",$1); print $1; exit}' /proc/asound/cards 2>/dev/null || true)
[ -n "$CARD" ] || exit 0

set_ctl() {
  amixer -c "$CARD" cset name="$1" "$2" >/dev/null 2>&1 || true
}

# Route FE XR_media1 (hw:0,1) -> BE XR_TDM7_RX (8x SmartPAs)
set_ctl "XR_TDM7_RX Mixer XR_media1" "1"

# 4x CS35L43 Woofers (WUL/WUR/WDL/WDR)
for p in WUL WUR WDL WDR; do
  set_ctl "$p PCM Source" "ASPRX1"
  set_ctl "$p Digital PCM Volume" "780"
  set_ctl "$p AMP Enable Switch" "1"
done

# 4x CS35L45 Tweeters (TUL/TUR/TDL/TDR)
for p in TUL TUR TDL TDR; do
  set_ctl "$p DACPCM Source" "ASP_RX1"
  set_ctl "$p AMP Mute" "0"
  set_ctl "$p Digital PCM Volume" "780"
  set_ctl "$p AMP Enable Switch" "1"
done

# Capture: CS47L92 Internal Mics (IN1R + IN2L) -> XR_TDM9_TX -> FE XR_media2 (hw:0,2)
set_ctl "Codec Fll2 Clock" "FLL2"
set_ctl "XR_media2 Mixer XR_TDM9_TX" "1"
set_ctl "DMIC Supply Mux" "OFF"
set_ctl "IN1 Mode" "Analog"
set_ctl "IN2 Mode" "Analog"
set_ctl "IN1R Analog Mux" "A"
set_ctl "IN2L Analog Mux" "A"
set_ctl "IN1R HPF Switch" "1"
set_ctl "IN2L HPF Switch" "1"
set_ctl "IN1R Volume" "20"
set_ctl "IN2L Volume" "20"
set_ctl "IN1R Digital Volume" "136"
set_ctl "IN2L Digital Volume" "136"
set_ctl "AIF1TX1 Input 1" "IN1R"
set_ctl "AIF1TX2 Input 1" "IN2L"
set_ctl "AIF1TX1 Input 1 Volume" "32"
set_ctl "AIF1TX2 Input 1 Volume" "32"
