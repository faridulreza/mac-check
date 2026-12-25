#!/bin/bash
# mac-check: inspect a second-hand Mac before buying it. Read-only.
# Built from src/ by build.sh; edit src/template.sh, not mac-check.sh.
VERSION=1.1.0

usage() { cat <<'X'
mac-check: inspect a second-hand Mac before you buy it. Read-only.

  mac-check                    full report
  mac-check --redact           hide serial numbers (for sharing)
  mac-check --battery-test 5   also run a 5 minute load test (unplug the charger first)
  sudo mac-check               also ask Apple whether a company manages this Mac
  mac-check --version | --help
X
}

# Everything runs inside main so that a cut-off "curl | bash" download runs nothing.
main() {
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
unset DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH; unalias -a

REDACT=0; TEST_MIN=0
while [ $# -gt 0 ]; do case "$1" in
  --redact) REDACT=1;;
  --battery-test) shift; TEST_MIN=${1:-10};;
  --version) echo "mac-check $VERSION"; exit 0;;
  -h|--help) usage; exit 0;;
  *) echo "unknown option: $1" >&2; exit 64;;
esac; shift; done
case "$TEST_MIN" in ''|*[!0-9]*) echo "--battery-test needs whole minutes" >&2; exit 64;; esac

TMP=$(mktemp -d) || exit 1
LOADPIDS=""
cleanup() { [ -n "$LOADPIDS" ] && kill $LOADPIDS 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT; trap 'exit 130' INT TERM
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then D0=$'\e[2m' R=$'\e[31m' G=$'\e[32m' Y=$'\e[33m' B=$'\e[1m' N=$'\e[0m'; else D0= R= G= Y= B= N=; fi

COND=100; NRED=0; NWARN=0; REDS=""; WARNS=""; INFOS=""; OKS=""
RULE="────────────────────────────────────────────────────────────────────────"
head1() { printf '\n  %s%s%s\n' "$B" "$1" "$N"; }
row()   { printf '    %-26s %s\n' "$1" "$2"; }
ok()    { OKS="$OKS$1"$'\n'; }
warn()  { NWARN=$((NWARN+1)); WARNS="$WARNS$1"$'\n'; }
red()   { NRED=$((NRED+1));   REDS="$REDS$1"$'\n'; }
info()  { INFOS="$INFOS$1"$'\n'; }
bar()   { # percent, colour -> 20-block gauge
  local n=$(( ($1+2)/5 )) i=0 o=""; [ $n -gt 20 ] && n=20
  while [ $i -lt 20 ]; do if [ $i -lt $n ]; then o="$o█"; else o="$o░"; fi; i=$((i+1)); done; printf '%s%s%s' "$2" "$o" "$N"; }
level() { if [ "$1" -ge "$2" ]; then echo "$G"; elif [ "$1" -ge "$3" ]; then echo "$Y"; else echo "$R"; fi; }
list()  { # title, items, mark, colour
  [ -z "$2" ] && return; printf '\n  %s%s%s\n' "$B$4" "$1" "$N"
  printf '%s' "$2" | while IFS= read -r l; do
    echo "$l" | fold -s -w 66 | awk -v m="$4$3$N" 'NR==1{print "    " m " " $0; next} {print "      " $0}'; done; }
lose()  { COND=$((COND-$1)); }
hide()  { if [ $REDACT = 1 ] && [ -n "$1" ]; then echo "[hidden]"; else echo "${1:-n/a}"; fi; }
num()   { case "$1" in ''|*[!0-9]*) return 1;; esac; }
calc()  { awk "BEGIN{printf \"$1\", $2}"; }
day()   { date -r "$1" '+%d %b %Y'; }
birth() { local t; t=$(stat -f %B "$1" 2>/dev/null); [ "${t:-0}" -gt 0 ] 2>/dev/null && echo "$t"; }
NOW=$(date +%s)
[ -t 2 ] && printf '  Checking this Mac...\r' >&2

# ---------- collect ----------
ioreg -rn AppleSmartBattery -w0 > "$TMP/batt" 2>/dev/null
ioreg -lw0 > "$TMP/io" 2>/dev/null
system_profiler -json SPHardwareDataType > "$TMP/hw" 2>/dev/null
system_profiler -json SPPowerDataType > "$TMP/pw" 2>/dev/null
js() { sed -nE "s/^ *\"$2\" : \"?([^\"]*[^\",])\"?,?\$/\1/p" "$TMP/$1" | head -1; }
bv() { grep -oE "\"$1\" ?= ?[0-9]+" "$TMP/batt" | head -1 | grep -oE '[0-9]+$'; }

MODEL=$(js hw machine_model); NAME=$(js hw machine_name); CHIP=$(js hw chip_type); [ -z "$CHIP" ] && CHIP=$(js hw cpu_type)
PART=$(js hw model_number); MEM=$(js hw physical_memory); SERIAL=$(js hw serial_number)
UDID=$(js hw provisioning_UDID); ALOCK=$(js hw activation_lock_status)
OSV=$(sw_vers -productVersion); OSMAJ=${OSV%%.*}
SER_IO=$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/"IOPlatformSerialNumber"/{print $4}')

# ---------- can the readings be trusted? ----------
[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" = 1 ] && red "Running inside a virtual machine: every reading here may be invented."
if csrutil status 2>/dev/null | grep -q 'status: enabled'; then ok "System Integrity Protection on."
else red "System Integrity Protection is off or customised: macOS may be modified to lie. Erase, reinstall, then re-run."; fi
if [ "$OSMAJ" -ge 11 ]; then
  if csrutil authenticated-root status 2>/dev/null | grep -qi enabled; then ok "Sealed system volume on (system tools are Apple's originals)."
  else red "Sealed system volume is off: system tools may be patched."; fi
fi
BA=$(nvram boot-args 2>/dev/null | cut -f2-); [ -n "$BA" ] && warn "Custom boot-args set: $BA"
for t in /usr/sbin/ioreg /usr/sbin/system_profiler /usr/bin/csrutil; do
  codesign --verify -R='anchor apple' "$t" 2>/dev/null || red "$t is not signed by Apple."
done
[ -n "$SER_IO" ] && [ -n "$SERIAL" ] && [ "$SER_IO" != "$SERIAL" ] && red "Serial number differs between two system sources."
[ -z "$SERIAL" ] && red "No serial number: logic board may have been reworked."

# ---------- factory record (Apple Silicon; stored outside the user-erasable volume) ----------
HWV=/System/Volumes/Hardware
FD=$HWV/FactoryData/System/Library/Caches/com.apple.factorydata
MFG=""; MFGSRC=""; ACT=""
utc() { # newest non-future certificate date in a DER file, as epoch
  openssl asn1parse -inform der -in "$1" 2>/dev/null | awk -F: '/UTCTIME/{print $NF}' | while read -r d; do
    date -juf %y%m%d%H%M%SZ "$d" +%s 2>/dev/null; done | awk -v n="$NOW" '$1<=n && $1>m{m=$1} END{if(m)print m}'; }
if [ -d "$FD" ]; then
  for f in "$FD"/pcrt-* "$FD"/mandev-fCfg-*; do
    [ -f "$f" ] && MFG=$(utc "$f") && [ -n "$MFG" ] && { MFGSRC="date inside Apple factory certificate"; break; }
  done
  FB=$(birth "$FD")
  [ -z "$MFG" ] && [ -n "$FB" ] && { MFG=$FB; MFGSRC="factory folder timestamp"; }
  if [ -n "$MFG" ] && [ -n "$FB" ]; then
    D=$(( (FB-MFG)/86400 )); D=${D#-}
    if [ "$D" -le 14 ]; then ok "Factory certificate and factory folder agree on build date."
    else warn "Factory certificate and folder dates differ by $D days (Apple repair, DFU restore, or altered files)."; fi
  fi
  if [ -n "$UDID" ] && ls "$FD" | grep -q '^pcrt-'; then
    if [ -e "$FD/pcrt-$UDID" ]; then ok "Factory record belongs to this logic board."
    else red "Factory record belongs to a different logic board."; fi
  fi
  LIVEP=$(sed -nE 's/.*"raw-panel-serial-number" = <"([^+"]+).*/\1/p' "$TMP/io" | head -1)
  FACTP=$(ls "$FD" | sed -n 's/^dCfg-//p')
  if [ -n "$LIVEP" ] && [ -n "$FACTP" ]; then
    if echo "$FACTP" | grep -qxF "$LIVEP"; then ok "Display is the one fitted at the factory."
    else warn "Display ID differs from factory record: screen was probably replaced."; fi
  else info "Could not confirm whether display is original on this model."; fi
fi
if [ -z "$MFG" ] && [ ${#SERIAL} = 12 ]; then # pre-2021 serials encode the half-year of manufacture
  YC=$(echo "$SERIAL" | cut -c4); IDX=$(awk -v c="$YC" 'BEGIN{print index("CDFGHJKLMNPQRSTVWXYZ",c)-1}')
  if [ "$IDX" -ge 0 ]; then
    YR=$((2010+IDX/2)); [ "$IDX" -le 3 ] && [ "$OSMAJ" -ge 12 ] && YR=$((YR+10))
    MFG=$(date -juf %Y%m%d "$YR$([ $((IDX%2)) = 0 ] && echo 0401 || echo 1001)" +%s); MFGSRC="serial number, +/- 3 months"
  fi
fi
U=$HWV/MobileActivation/ucrt/ucrt.pem
if [ -f "$U" ]; then
  AD=$(sed 's/\(-----END CERTIFICATE-----\).*/\1/' "$U" | openssl x509 -noout -startdate 2>/dev/null | cut -d= -f2)
  [ -n "$AD" ] && ACT=$(date -juf '%b %d %T %Y %Z' "$AD" +%s 2>/dev/null)
fi
ACTB=$(plutil -p $HWV/MobileActivation/internal/data_ark.plist 2>/dev/null | awk -F'"' '/"-LastActivated"/{print $4}')
SETUP=$(birth /var/db/.AppleSetupDone)

# ---------- SSD ----------
base64 -D > "$TMP/s.gz" <<'B64'
H4sIAAAAAAACA+2deXgUVbbAb3cnoSMhLEFocKHFDdwSkjQJKtJNJzHRkMROggwuRaVSSXfSdMfqakir82wGwhgxfmkf+nBHnUGI
+mTcnqJCRAZ483SMiIjLYFxptzcaByQq9ju36nZSXdlw+b73h+f3fbfuOefeOnXuUrey1O3+249bthJCjAZCRkFuIsQOWX43HNLB
lkYUwpB2b6Y2giAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiAIgiDIr86r33354yhCDCaQjZAyIDWn
ENJCrEr5FEjFkDiuwnFx4eJCV/lAH4ZjuA71s99A/VQVLqoa5PxxuhOYnqxJRIlDFpvl/mp6f50pqr87k/r1BJKUDzPQnB+QgzWB
If0tHq36q9PoWszMX0qCP84teptEabD4mL+3Nbpx2PiEgCx5fPVDxHdnmuovy9CvazHqms9xQd9yj6+W8/jq/IP4e3mM6m+RRjeO
MK5RxU+Bo8rBOcvLKqvi45cwrrrcxJKRmaCdddqGDuVvvWZ+mIaJi+Pq/XKCnuhvPfOXxcrX6/zR8Rw/ZDs1BVZdO61Dt1ONw8tz
gdDSGr+Xa5KlIf3dqNG1cdEP6Zic0K5aXub17ezXb2T+zBrdNMJ4qvd7aUnZpYUFJfG5kcXaae/XKd3m/ntYuw5MJyScxerRrhgH
+W5N+X7Qu+CEjdmqK9o/FuoP9Km02Tawg5HebhVk4JyO1x+KcC4hMwaxp7MhordJZjAgZXo9NZm1IW8tKz+B+RWmZbVd/17eysjj
f8xakXNSdTY7T20jRGU6QZHVvrQ3nKVbwuDaYcsg608au7csfXMiw0C9ZlaGArK4NLPUUyPxUiizSOKXisv9UmMgs6T8Uo98Xl3c
kLlQlAIevy+Q6VCL+vy6NX5TjQ/CUn77cH6dfkks8gd9MIHA3eAXSKzDrpOvuY5pRnmyEn+8LyGplzxv/nnQr54atd1nsP7Zn63O
xZlMp+NNOYnpFXmEtBuO/flVXdz6seNyx0JHtaOqsnjFF/kQVPGa5I9TaUaKWwu7itvuefloLLZLGanSNbYtqTSb+xxks2KzDpe2
9pS29kbL4HlR0rpDY7lQsewEZ2HF2bjiNtvfIfTS1m+j2VAG6nuKehBOiFqTqLvS1k+KW9+OloPyLO2d4ta2Trh2S+fYlm1w/TUv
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
l4i6LcSoTte8CquRpB3bE7xv14nBfa4NyJ2Tm2uzZefbhPw52XXZQg6fI/I2oUbIE3Jn52XzYl5WHlkXsraXPSymB5tvTr5k/WZX
WUN4266pD557ZE/ehsnO3tUjXfSSE1ad/WFN76EUS86DoQu+3+ZPuumV5ZnJd39Qa9prPvWJF55/4/ePyWeevPaeC19J32K8rfKP
L5/yhHD26cHzv9l59ZL/bap+8/vCFx+eJk7fc0Zmt2tzydf/zDn13884//opt382feddr6Rb7s3+t7T7Lm95ID9YXxu+6evLn1rT
8O09945/UkyyfplS/cgD0IUGdudCl4/GNwYRBEEQ5KdA9//H/wX//7r/3647gek/df9/F/u9zpvUrw+/v374/f8XsvcgOjW61l98
/39agr+h9///wPzt1+i/ZP//Xt3+/72/cP9/Unri/n+q/6z9/3bduOryn7z/367b/2//hfv/7br9//aB+//HDdlOTUFY187w0O1U
4xhh/z/zF9bo+v3/kxLaNfz+/3A4cT9NOPwz9/936trJbojNI+3/72T7/zt1+/9Bp1v91m1P3P/ftV2N4cgOQmaMsP9/8jDtWLJD
3XOu51j3/1fPuLI185zzL/rz/+zaUX/WwVE/d/9/F+7/V4jv/9+9PXH/Px1vSnz/v3XXT9v/r+cH/5ZN39UbNh3hjJsOX27a9K/y
pE1Hr0vedNRpiMRMqa/BuLSbeXuv2WDv3WiaeiSWSZ7NAVtgsb03F/K1V9t7Yej2GCB9YMro+NA0sSPFQNYeMpEOvR2avfYbsCs+
q+29RvB5CsiQIkYoU+QwiXSbju+g5xwlZO0HT5AI+HG9D7bJUGcJIbl20N8lZGJ3pv3ZVLDBJMw9HPd7mb03g8Z3ICcyEfzbQH7K
aIh8lxx2fZ95+57rTnm454KqnT3XnfVxz7djwq67z791z91T1/eceNO7Pe8uivZ0myZ1vA/X/gCuR2OGx4vrMMQBg/fkEbjGAZB7
Ie+CfJ6JfO4wkKpuk6VDjd0QeQXssOY+qbbLGHmVnjua2GIZpDc2jTz73alkzvcmovSZ4/iw6wND2PXSxLDrtGlhV6El7No5Nex6
yBx2wbCupdf7Fur/EK8P5X+AMtNJYVfS6LAr2Rh2rc4Iu86E/DnaV1D/w5Uk8lGA9iFth6WD2mERtB3JsPfuTyFPxkaTXrPJ3jsl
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
B64
gunzip -c "$TMP/s.gz" > "$TMP/s" 2>/dev/null; chmod +x "$TMP/s"
# macOS lets one process at a time read SMART, so retry if something else holds it.
for _ in 1 2 3 4 5 6 7 8 9 10; do "$TMP/s" > "$TMP/smart" 2>/dev/null && break; sleep "0.$((RANDOM%5+1))"; done
sv() { sed -n "s/^$1=//p" "$TMP/smart"; }
S_USED=$(sv used); S_W=$(sv written_gb); S_R=$(sv read_gb); S_H=$(sv power_on_hours); S_PC=$(sv power_cycles)
S_US=$(sv unsafe_shutdowns); S_ERR=$(sv media_errors); S_CW=$(sv critical_warning); S_SP=$(sv spare)
DISK=$(diskutil info disk0 2>/dev/null | sed -nE 's/^ *Disk Size: *([^(]*[^ (]).*/\1/p')

# ---------- battery ----------
CYC=$(bv CycleCount); DES=$(bv DesignCapacity); RAW=$(bv AppleRawMaxCapacity); NOM=$(bv NominalChargeCapacity)
VOLT=$(bv Voltage); BSER=$(sed -nE 's/^[ |]*"(Serial|BatterySerialNumber)" = "(.*)"/\2/p' "$TMP/batt" | head -1)
UIH=$(js pw sppower_battery_health_maximum_capacity | tr -dc 0-9); BCOND=$(js pw sppower_battery_health)
HASB=0; num "$CYC" && num "$DES" && [ "$DES" -gt 0 ] && HASB=1
[ -z "$NOM" ] && NOM=$RAW
HEALTH=""; [ $HASB = 1 ] && num "$NOM" && HEALTH=$((NOM*100/DES))
# Older 17-char Apple part serials: site(3) year(1) week(2) weekday(1). Newer ones are random, so range-check.
BMFG=""
if echo "$BSER" | grep -qE '^[A-Z0-9]{3}[0-9](0[1-9]|[1-4][0-9]|5[0-3])[1-7][A-Z0-9]{10}$'; then
  Y1=$(echo "$BSER" | cut -c4); W1=$(echo "$BSER" | cut -c5-6); YN=$(date +%Y); BY=$((YN/10*10+Y1)); [ $BY -gt "$YN" ] && BY=$((BY-10))
  BMFG=$(( $(date -juf %Y%m%d%H%M%S "${BY}0101000000" +%s) + (10#$W1-1)*604800 ))
  [ $BMFG -gt $NOW ] && BMFG=""
fi

# ---------- age ----------
AGED=""; [ -n "$MFG" ] && AGED=$(( (NOW-MFG)/86400 )); [ "${AGED:-1}" -lt 1 ] && AGED=1
# Activation is re-issued after an erase, so only trust it as start of use when it is not recent.
USED=$AGED; USESRC="since manufacture (upper bound)"
if [ -n "$ACT" ] && [ $((NOW-ACT)) -gt 7776000 ]; then USED=$(( (NOW-ACT)/86400 )); USESRC="since activation on $(day "$ACT")"; fi
yrs() { calc "%.1f years" "$1/365.25"; }

# ---------- usage estimate from SSD counters (these survive an erase) ----------
# Assumed typical daily use, low to high: 1.5-5 active hours, 20-80 GB written, 1-3 power cycles.
# These rates are rough assumptions, so take the median of the three and report a range.
med() { printf '%s\n' "$@" | sort -n | sed -n 2p; }
E_LO=""; E_HI=""; USAGE=""; REUSED=0
if num "$S_H" && num "$S_W" && num "$S_PC"; then
  E_LO=$(med $((S_H/5)) $((S_W/80)) $((S_PC/3))); E_HI=$(med $((S_H*2/3)) $((S_W/20)) "$S_PC")
  if [ -n "$USED" ]; then
    # More use than fits since the recorded activation, on an older Mac: it was used before that.
    [ "$USED" -lt $((AGED-180)) ] && [ "$E_LO" -gt $((USED*5/4)) ] && REUSED=1
    if [ $REUSED = 1 ]; then USED=$AGED; USESRC="since manufacture (upper bound)"; fi
    MID=$(( (E_LO+E_HI)/2 ))
    if [ $((MID*2)) -lt "$USED" ]; then USAGE="light"; elif [ $((MID*2)) -gt $((USED*4)) ]; then USAGE="heavy"; else USAGE="typical"; fi
    if [ -n "$MFG" ]; then # cannot have been used for longer than it has existed
      [ "$E_HI" -gt "$AGED" ] && E_HI=$AGED; [ "$E_LO" -gt "$AGED" ] && E_LO=$AGED; fi
  fi
  if [ "$E_HI" -lt 60 ]; then EST="under 2 months"
  elif [ $((E_HI-E_LO)) -lt 60 ]; then EST="about $(yrs "$E_HI")"
  else EST="$(calc %.1f "$E_LO/365.25") to $(yrs "$E_HI")"; fi
fi

# Details are buffered so the summary can be printed first.
exec 3>&1 > "$TMP/details"
head1 "MACHINE"
row "Model" "$NAME ($MODEL), $CHIP, $MEM"
row "Storage" "${DISK:-n/a}"
row "Serial" "$(hide "$SERIAL")"
case "$PART" in
  M*) K="new retail unit";; F*) K="APPLE REFURBISHED";; N*) K="APPLE SERVICE REPLACEMENT";;
  P*) K="engraved retail unit";; Z*) K="custom-configured";; 3*) K="STORE DEMO UNIT";; *) K="";; esac
row "Part number" "${PART:-n/a}${K:+  -> $K}"
row "macOS" "$OSV"

head1 "AGE"
if [ -n "$MFG" ]; then row "Manufactured" "$(day "$MFG")  ($MFGSRC)"; row "Age" "$(yrs "$AGED")"
else row "Manufactured" "unknown; check serial at checkcoverage.apple.com"; fi
[ -n "$BMFG" ] && row "Battery manufactured" "week of $(day $BMFG)  (from its serial, best guess)"
[ -n "$ACT" ] && row "Latest activation on record" "$(day "$ACT")${ACTB:+  (macOS build $ACTB)}"
[ -n "$SETUP" ] && row "Current macOS set up" "$(day "$SETUP")"
if [ -n "$ACT" ] && [ $((NOW-ACT)) -gt 7776000 ]; then FIRST="about $(date -r "$ACT" '+%b %Y'), or earlier if it was erased then"
else FIRST="unknown: recently erased or no activation record"; fi
if [ $REUSED = 1 ]; then
  FIRST="before $(date -r "$ACT" '+%b %Y'); SSD shows earlier use"
  warn "SSD shows more use than fits since the $(day "$ACT") activation: the Mac was probably used and erased before then. Ask about earlier owners."
fi

head1 "BATTERY"
if [ $HASB = 1 ]; then
  row "Cycle count" "$CYC of 1000 rated"
  row "Health shown by macOS" "${UIH:-n/a}%, condition: ${BCOND:-n/a}"
  row "Health from raw capacity" "${HEALTH:-n/a}%  ($NOM of $DES mAh)"
  row "Full charge now" "${RAW:-n/a} mAh"
  row "Battery serial" "$(hide "$BSER")"
  [ -n "$USED" ] && row "Average use" "$(calc %.1f "$CYC*7/$USED") cycles/week $USESRC"
else row "Battery" "none found (desktop Mac?)"; fi

head1 "SSD"
if [ -n "$S_W" ]; then
  row "Wear used" "$S_USED%  (spare blocks $S_SP%)"
  row "Written / read" "$(calc %.1f "$S_W/1000") TB / $(calc %.1f "$S_R/1000") TB"
  [ -n "$USED" ] && row "Written per day" "$(calc %.0f "$S_W/$USED") GB $USESRC"
  row "Powered-on hours" "$S_H  (active time only; real use is higher)"
  row "Power cycles / unsafe" "$S_PC / $S_US"
  row "Media errors" "$S_ERR"
  if [ -n "$E_LO" ]; then
    head1 "USAGE ESTIMATE (from SSD counters)"
    row "Amount of use" "$EST at a typical pace"
    if [ -n "$USED" ]; then
      row "Active use per day" "$(calc %.1f "$S_H/$USED") hours $USESRC"
      row "Intensity" "$USAGE for its age"
    fi
    row "Cannot be newer than" "$((S_H/24)) days (hours counter running nonstop)"
  fi
else row "SMART" "not readable (older SATA drive, or access blocked)"; fi

# ---------- analysis: SSD ----------
if [ -n "$S_W" ]; then
  if [ "$S_CW" != 0 ]; then red "SSD reports a critical warning. Do not buy."; lose 50; fi
  if [ "$S_ERR" -gt 0 ]; then red "SSD has $S_ERR media errors. SSD is soldered on most Macs."; lose 30; fi
  if   [ "$S_USED" -ge 80 ]; then red "SSD ${S_USED}% worn."; lose 40
  elif [ "$S_USED" -ge 40 ]; then warn "SSD ${S_USED}% worn."; lose 20
  elif [ "$S_USED" -ge 15 ]; then info "SSD ${S_USED}% worn: noticeable use, long life left."; lose 7
  else ok "SSD wear low (${S_USED}%)."; fi
  [ -n "$AGED" ] && [ -n "$MFG" ] && [ "$S_H" -gt $((AGED*24+4392)) ] && red "SSD hours exceed the machine's age: build date or SMART data is false."
  if [ -n "$MFG" ] && [ "$AGED" -gt 365 ] && [ "$S_W" -lt 500 ]; then
    warn "SSD almost unused on a $(yrs "$AGED") old Mac: barely used, or SSD/logic board replaced. Ask."; fi
else warn "No SSD data, so battery claims cannot be cross-checked."; fi

# ---------- analysis: battery, including tampering ----------
if [ $HASB = 1 ]; then
  H=${HEALTH:-100}
  if   [ "$H" -lt 80 ]; then warn "Battery at ${H}%: below Apple's 80% service line. Budget for replacement."; lose 25
  elif [ "$H" -lt 87 ]; then info "Battery at ${H}%: replacement likely within a year or two."; lose 20
  elif [ "$H" -lt 93 ]; then lose 5; fi
  if [ "$CYC" -ge 1000 ]; then warn "Cycle count past rated life."; lose 15; elif [ "$CYC" -ge 600 ]; then lose 8; fi
  [ "$CYC" -ge 60 ] && [ "$CYC" -le 700 ] && [ "$H" -lt $((97-CYC/50)) ] && info "Battery aging faster than Apple's rating (80% at 1000 cycles): $((100-H))% lost in $CYC cycles. Heat or age, common."
  case "$BCOND" in *[Ss]ervice*|*[Rr]eplace*|*[Pp]oor*|*[Ff]air*) warn "macOS asks for battery service."; lose 10;; esac
  T0=$((NRED+NWARN))
  if num "$UIH" && [ -n "$HEALTH" ]; then D=$((UIH-HEALTH)); [ "$HEALTH" -gt 100 ] && D=$((UIH-100)); D=${D#-}
    [ "$D" -gt 7 ] && red "macOS health (${UIH}%) and raw capacity (${HEALTH}%) disagree by $D points: tampered or uncalibrated battery."; fi
  [ "$H" -gt 112 ] && red "Capacity ${H}% of design is not credible: rewritten battery chip."
  [ "$CYC" -ge 300 ] && [ "$H" -ge 99 ] && red "$CYC cycles with ${H}% health is not credible: capacity was probably reset."
  [ "$CYC" -lt 60 ] && [ "$H" -lt 85 ] && red "Only $CYC cycles but ${H}% health: cycle count was probably reset."
  if [ -n "$MFG" ] && [ -n "$BMFG" ]; then
    D=$(( (BMFG-MFG)/86400 ))
    if [ $D -gt 60 ]; then warn "Battery made about $((D/30)) months after the Mac: replaced. Ask for the Apple invoice."
    elif [ $D -lt -400 ]; then warn "Battery made over a year before the Mac: possibly a transplanted pack."
    else ok "Battery date fits Mac build date: consistent with original battery."; fi
  else info "Battery serial carries no readable date: originality not confirmed."; fi
  if [ -n "$S_W" ] && [ "$CYC" -lt 60 ] && { [ "$S_H" -gt 800 ] || [ "$S_W" -gt 20000 ]; }; then
    warn "Only $CYC cycles, yet SSD shows heavy use ($S_H h, $((S_W/1000)) TB written): battery replaced, count reset, or always plugged in."; fi
  # Expected pack energy in Wh (Apple specs): catches a wrong or fake pack
  case "$MODEL" in
    MacBookAir10,1) WH=49.9;; Mac14,2|Mac15,12) WH=52.6;; Mac16,12) WH=53.8;; Mac14,15|Mac15,13|Mac16,13) WH=66.5;;
    MacBookPro17,1|Mac14,7) WH=58.2;; MacBookPro18,[34]|Mac14,[59]|Mac15,3) WH=70;; Mac15,[68]|Mac15,10|Mac16,[168]) WH=72.4;;
    MacBookPro18,[12]|Mac14,6|Mac14,10|Mac15,[79]|Mac15,11|Mac16,[57]) WH=99.8;; *) WH="";; esac
  if [ -n "$WH" ] && num "$VOLT"; then
    P=$(awk -v v="$VOLT" -v d="$DES" -v w="$WH" 'BEGIN{c=int(v/4000+0.5); printf "%d", d*c*3.86/1000/w*100}')
    if [ "$P" -lt 88 ] || [ "$P" -gt 112 ]; then red "Battery design capacity does not match this model (${P}% of Apple spec): wrong or fake pack."
    else ok "Battery design capacity matches Apple spec for this model."; fi
  fi
  [ $((NRED+NWARN)) = $T0 ] && ok "No sign of battery tampering in cross-checks."
fi

# ---------- ownership locks ----------
case "$ALOCK" in *enabled*) red "Activation Lock is ON. Seller must sign out of iCloud and erase before you pay.";;
  *disabled*) ok "Activation Lock off.";; *) warn "Activation Lock state unknown: check System Settings.";; esac
ENR=$(profiles status -type enrollment 2>/dev/null)
if echo "$ENR" | grep -qE ': Yes'; then red "Managed by a company or school (MDM). It can be locked remotely. Do not buy."
else info "Not currently enrolled in company management."; fi
if [ "$(id -u)" = 0 ]; then
  DEP=$(profiles show -type enrollment 2>&1)
  if echo "$DEP" | grep -qE 'ConfigurationURL|OrganizationName'; then red "Apple lists this Mac as owned by an organisation. Do not buy."
  else info "Apple enrollment lookup returned no organisation (needs internet to be meaningful)."; fi
else info "Run with sudo + internet to also check Apple's company-ownership list."; fi

# ---------- optional load test ----------
if [ "$TEST_MIN" -gt 0 ] && [ $HASB = 1 ]; then
  head1 "LOAD TEST ($TEST_MIN min, all CPU cores)"
  if ! pmset -g batt | head -1 | grep -q 'Battery Power'; then row "Not run" "charger is connected; unplug it and run again"
    warn "Load test skipped because the charger is connected."
  else
    snap() { ioreg -rn AppleSmartBattery -w0 > "$TMP/batt"; T_C=$(bv AppleRawCurrentCapacity); T_V=$(bv Voltage); T_P=$(pmset -g batt | grep -oE '[0-9]+%' | head -1 | tr -d %); }
    CELLS=$(calc %d "int($VOLT/4000+0.5)"); snap; C0=$T_C; P0=$T_P; PV=$T_P; JUMP=0; LOWV=0; MINV=99999
    printf '  Load test running for %s min. Keep the charger unplugged; Ctrl-C stops it.\n' "$TEST_MIN" >&3
    for _ in $(seq "$(sysctl -n hw.ncpu)"); do yes > /dev/null & LOADPIDS="$LOADPIDS $!"; done
    for m in $(seq $((TEST_MIN*2))); do
      sleep 30; snap; CV=$((T_V/CELLS)); [ $CV -lt $MINV ] && MINV=$CV
      [ $((PV-T_P)) -ge 4 ] && JUMP=1; [ "$T_P" -ge 40 ] && [ $CV -lt 3500 ] && LOWV=1; PV=$T_P
      printf '  %4ds  %3s%%  %5s mAh  %s mV/cell\n' $((m*30)) "$T_P" "$T_C" $CV >&3
      [ $m = 2 ] && C1=$T_C   # gauge re-estimates when load starts, so time the drain from 60 s on
    done
    kill $LOADPIDS 2>/dev/null; wait $LOADPIDS 2>/dev/null; LOADPIDS=""
    USEDM=$((C0-T_C)); row "Used" "$USEDM mAh, $((P0-PV)) percentage points, lowest $MINV mV/cell"
    [ "$TEST_MIN" -gt 1 ] && [ $((C1-T_C)) -gt 0 ] && row "Full charge at this load" "about $(calc %.1f "$RAW/(($C1-$T_C)*60/($TEST_MIN-1))") hours"
    if [ $JUMP = 1 ] || [ $LOWV = 1 ]; then red "Charge fell suddenly or voltage sagged under load: real capacity is lower than claimed."; lose 20
    elif [ "$P0" -gt 80 ]; then info "Load test: voltage held, but it started at ${P0}%, where weak batteries still look fine. Repeat at 30-60%."
    else ok "Load test: smooth discharge, voltage held."; fi
  fi
fi

# ---------- report ----------
exec 1>&3 3>&-
[ $COND -lt 0 ] && COND=0
SCORED=1; [ $HASB = 0 ] && [ -z "$S_W" ] && SCORED=0
if [ $COND -ge 85 ]; then C="very good"; elif [ $COND -ge 70 ]; then C="good, normal wear"; elif [ $COND -ge 50 ]; then C="fair, negotiate"; else C="poor"; fi
[ $NRED -gt 0 ] && C="unverified, see red flags"
s() { [ "$1" = 1 ] || echo s; }
if   [ $NRED -gt 0 ];   then VC=$R; V="STOP: $NRED red flag$(s $NRED). Do not pay until explained."
elif [ $NWARN -gt 0 ];  then VC=$Y; V="ASK FIRST: $NWARN point$(s $NWARN) the seller should explain."
elif [ $SCORED = 0 ];   then VC=$Y; V="NOT ENOUGH DATA to judge this Mac."
elif [ $COND -lt 50 ];  then VC=$R; V="POOR CONDITION: readings agree, but it is heavily worn."
elif [ $COND -lt 70 ];  then VC=$Y; V="WORN: readings agree. Negotiate the price."
else VC=$G; V="LOOKS GOOD: readings agree, no sign of tampering."; fi
sum() { printf '  %-16s %s\n' "$1" "$2"; }
printf '\n  %sMAC-CHECK REPORT%s  %s%s%s\n' "$B" "$N" "$D0" "$(date '+%d %b %Y, %H:%M')" "$N"
printf '  %s\n' "$NAME, $CHIP, $MEM memory, ${DISK:-unknown} storage"
printf '  %s\n\n  %s%s%s\n\n' "$RULE" "$B$VC" "$V" "$N"
[ $SCORED = 1 ] && sum "Condition" "$(bar $COND "$(if [ $NRED -gt 0 ]; then echo "$R"; else level $COND 70 50; fi)")  $COND/100  $C"
[ -n "$HEALTH" ] && sum "Battery health" "$(bar "$HEALTH" "$(level "$HEALTH" 87 80)")  $HEALTH%  $CYC cycles"
if [ -n "$S_USED" ]; then L=$((100-S_USED)); [ $L -lt 0 ] && L=0
  sum "SSD life left" "$(bar $L "$(level $L 60 20)")  $L%  $(calc %.1f "$S_W/1000") TB written"; fi
[ -n "$MFG" ] && sum "Age" "$(yrs "$AGED"), made $(day "$MFG")"
sum "First used" "$FIRST"
[ -n "$E_LO" ] && sum "Estimated use" "$EST${USAGE:+, $USAGE for its age}"
printf '\n  %s\n' "$RULE"
list "RED FLAGS" "$REDS" "✗" "$R"
list "ASK THE SELLER" "$WARNS" "!" "$Y"
list "GOOD TO KNOW" "$INFOS" "•" ""
list "CHECKS PASSED" "$OKS" "✓" "$G"
printf '\n  %s\n' "$RULE"
cat "$TMP/details"
printf '\n  %s\n' "$RULE"
list "STILL CHECK BY HAND" "Serial matches the case engraving and checkcoverage.apple.com.
Seller erases the Mac in front of you, and it sets up over Wi-Fi with no lock or company screen.
Screen, keys, ports, speakers, camera, hinge, liquid damage.
" "☐" ""
printf '\n  %sCondition is a rule-of-thumb score for battery and SSD only.%s\n\n' "$D0" "$N"
}

main "$@"
