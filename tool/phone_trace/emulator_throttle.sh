#!/usr/bin/env bash
# 把模擬器限速成一支約比使用者的手機慢一倍的手機（ADR 0096，docs/agents/emulator.md「找卡頓」）：
# 模擬器的 4 個處理器釘在 cpu 4-7（四個實體核），這四核鎖在最低頻率，同一實體核的另一半
# （cpu 12-15）各跑一個空轉迴圈分走一半。要 sudo；只在家裡的 Linux 筆電（AMD，amd-pstate）用過。
#
# 用法：tool/phone_trace/emulator_throttle.sh on｜off｜check
# check：限速、120Hz、用顯示卡畫、無障礙服務連著，都對才回 0（emulator_round.sh 每輪先跑）。
set -e
state="${TMPDIR:-/tmp}/night-reader-throttle"
# 同機可能另有虛擬機。只認指定 Android 模擬器的啟動參數。
emulator_pid() {
  local serial="${ANDROID_SERIAL:-$(adb get-serialno 2>/dev/null)}" avd candidate arg found
  local -a argv
  [[ "$serial" =~ ^emulator-[0-9]+$ ]] || return 0
  avd=$(adb -s "$serial" emu avd name 2>/dev/null | tr -d '\r' | sed -n '1p')
  [ -n "$avd" ] || return 0
  found=
  for candidate in $(pgrep -f '^([^ ]*/)?qemu-system-x86_64(-headless)? '); do
    mapfile -d '' -t argv < "/proc/$candidate/cmdline" || continue
    local name= port=
    for ((arg=1; arg<${#argv[@]}; arg++)); do
      case "${argv[arg]}" in
        -avd) name=${argv[arg+1]} ;;
        -port|-ports) port=${argv[arg+1]%%,*} ;;
      esac
    done
    [[ "$name" = "$avd" && ( -z "$port" || "$port" = "${serial#emulator-}" ) ]] || continue
    [ -z "$found" ] || return 0
    found="$candidate"
  done
  echo "$found"
}
pid=$(emulator_pid)
cpus="4 5 6 7 12 13 14 15"
if [ "$1" = on ]; then
  [ -n "$pid" ] || { echo '模擬器沒在跑'; exit 1; }
  mkdir -p "$state"
  [ -f "$state/cpufreq" ] || for c in $cpus; do d=/sys/devices/system/cpu/cpu$c/cpufreq
    echo "$c $(cat $d/scaling_min_freq) $(cat $d/scaling_max_freq) $(cat $d/energy_performance_preference)"
  done > "$state/cpufreq"
  for c in $cpus; do d=/sys/devices/system/cpu/cpu$c/cpufreq
    echo performance | sudo tee $d/energy_performance_preference >/dev/null
    low=600000  # 這台實際停在約 1.2GHz（amd-pstate 的最低線性頻率），校正時就是這樣
    echo "$low" | sudo tee $d/scaling_min_freq >/dev/null; echo "$low" | sudo tee $d/scaling_max_freq >/dev/null
  done
  taskset -a -cp 4-7 "$pid" >/dev/null
  if [ ! -f "$state/burn" ]; then
    for c in 12 13 14 15; do taskset -c $c sh -c 'while :; do :; done' & echo $! >> "$state/burn"; done
  fi
  echo "限速中：cpu4 $(cat /sys/devices/system/cpu/cpu4/cpufreq/scaling_cur_freq) kHz"
elif [ "$1" = off ]; then
  [ -f "$state/burn" ] && { kill $(cat "$state/burn") 2>/dev/null || true; rm "$state/burn"; }
  if [ -f "$state/cpufreq" ]; then
    while read c mn mx epp; do d=/sys/devices/system/cpu/cpu$c/cpufreq
      echo "$mx" | sudo tee $d/scaling_max_freq >/dev/null; echo "$mn" | sudo tee $d/scaling_min_freq >/dev/null
      echo "$epp" | sudo tee $d/energy_performance_preference >/dev/null
    done < "$state/cpufreq"; rm "$state/cpufreq"
  fi
  [ -n "$pid" ] && taskset -a -cp 0-15 "$pid" >/dev/null
  echo 已還原
elif [ "$1" = check ]; then
  bad=
  [ -n "$pid" ] || { echo '模擬器沒在跑'; exit 1; }
  for c in 4 5 6 7; do
    [ "$(cat /sys/devices/system/cpu/cpu$c/cpufreq/scaling_max_freq)" = 600000 ] || bad="$bad cpu$c 沒鎖頻率;"
  done
  LC_ALL=C taskset -cp "$pid" | grep -q ': 4-7$' || bad="$bad 模擬器沒釘在 cpu4-7;"
  n=0; [ -f "$state/burn" ] && for b in $(cat "$state/burn"); do kill -0 "$b" 2>/dev/null && n=$((n + 1)); done
  [ "$n" = 4 ] || bad="$bad 空轉迴圈只剩 $n 個;"
  adb shell dumpsys display | grep -q 'fps=120' || bad="$bad 螢幕不是 120Hz;"
  adb shell dumpsys SurfaceFlinger | grep '^GLES' | grep -qiE 'AMD|NVIDIA' || bad="$bad 沒用顯示卡畫;"
  # 讀者手機常開著無障礙服務（GKD、隨選朗讀），App 會多做畫面描述；agent-device 連著時也一樣。
  adb shell dumpsys accessibility | grep -q 'Ui Automation\|Bound services:{Service' || bad="$bad 無障礙服務沒連著（先用 agent-device 截一次圖）;"
  if [ -n "$bad" ]; then echo "限速環境不對：$bad"; exit 1; fi
  echo 限速環境正常
else
  echo '用法：emulator_throttle.sh on｜off｜check'; exit 1
fi
