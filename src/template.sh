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
@@HELPER@@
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
