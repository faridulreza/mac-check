#!/bin/bash
# mac-check: inspect a second-hand Mac before buying it. Read-only.
# Built from src/ by build.sh; edit src/template.sh, not mac-check.sh.
VERSION=2.1.0

usage() { cat <<'X'
mac-check: inspect a second-hand Apple Silicon Mac before you buy it.

  mac-check                    full report, changes nothing
  mac-check --test-hardware    also test keyboard, screen, speakers, camera, ports by hand
  mac-check --battery-test 5   also run a 5 minute load test (unplug the charger first)
  mac-check --speed-test       also measure SSD speed (writes a 1 GB file, then deletes it)
  mac-check --full             all three tests above
  mac-check --save [folder]    also save the report as a PDF (default: Desktop)
  mac-check --redact           hide serial numbers (for sharing)
  sudo mac-check               also ask Apple whether a company manages this Mac
  mac-check --version | --help
X
}

# Everything runs inside main so that a cut-off "curl | bash" download runs nothing.
main() {
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
unset DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH; unalias -a

REDACT=0; TEST_MIN=0; HANDS=0; SPEED=0; SAVE=""
while [ $# -gt 0 ]; do case "$1" in
  --redact) REDACT=1;;
  --test-hardware) HANDS=1;;
  --speed-test) SPEED=1;;
  --full) HANDS=1; SPEED=1; [ "$TEST_MIN" = 0 ] && TEST_MIN=5;;
  --save) SAVE=$HOME/Desktop; case "${2:-}" in ''|-*) ;; *) SAVE=$2; shift;; esac;;
  --battery-test) shift; TEST_MIN=${1:-10};;
  --version) echo "mac-check $VERSION"; exit 0;;
  -h|--help) usage; exit 0;;
  *) echo "unknown option: $1" >&2; exit 64;;
esac; shift; done
case "$TEST_MIN" in ''|*[!0-9]*) echo "--battery-test needs whole minutes" >&2; exit 64;; esac

[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || { echo "mac-check supports Apple Silicon Macs (M1 and later) only." >&2; exit 1; }
[ -z "$SAVE" ] || { [ -d "$SAVE" ] && [ -w "$SAVE" ]; } || { echo "Cannot save to $SAVE" >&2; exit 1; }
TMP=$(mktemp -d) || exit 1
LOADPIDS=""; SPF=""
cleanup() { [ -n "$LOADPIDS" ] && kill $LOADPIDS 2>/dev/null; [ -n "$SPF" ] && rm -f "$SPF"; rm -rf "$TMP"; }
trap cleanup EXIT; trap 'exit 130' INT TERM
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then D0=$'\e[2m' INV=$'\e[7m' R=$'\e[31m' G=$'\e[32m' Y=$'\e[33m' B=$'\e[1m' N=$'\e[0m'; else D0= INV= R= G= Y= B= N=; fi

COND=100; NRED=0; NWARN=0; K_BAT=""; K_SCR=""; K_SYS=""; K_LOCK=""; BATSUS=0; REDS=""; WARNS=""; INFOS=""; OKS=""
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
ioreg -rn AppleSmartBattery -l -w0 > "$TMP/battl" 2>/dev/null
ioreg -lw0 > "$TMP/io" 2>/dev/null
system_profiler -json SPHardwareDataType > "$TMP/hw" 2>/dev/null
system_profiler -json SPPowerDataType > "$TMP/pw" 2>/dev/null
js() { sed -nE "s/^ *\"$2\" : \"?([^\"]*[^\",])\"?,?\$/\1/p" "$TMP/$1" | head -1; }
bv() { grep -oE "\"$1\" ?= ?[0-9]+" "$TMP/batt" "$TMP/battl" -h | head -1 | grep -oE '[0-9]+$'; } # some models keep keys in child nodes

MODEL=$(js hw machine_model); NAME=$(js hw machine_name); CHIP=$(js hw chip_type)
PART=$(js hw model_number); MEM=$(js hw physical_memory); SERIAL=$(js hw serial_number)
UDID=$(js hw provisioning_UDID); ALOCK=$(js hw activation_lock_status)
OSV=$(sw_vers -productVersion)
SER_IO=$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/"IOPlatformSerialNumber"/{print $4}')

# ---------- can the readings be trusted? ----------
[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" = 1 ] && red "Running inside a virtual machine: every reading here may be invented."
if csrutil status 2>/dev/null | grep -q 'status: enabled'; then ok "System Integrity Protection on."
else red "System Integrity Protection is off or customised: macOS may be modified to lie. Erase, reinstall, then re-run."; fi
if csrutil authenticated-root status 2>/dev/null | grep -qi enabled; then ok "Sealed system volume on (system tools are Apple's originals)."
else red "Sealed system volume is off: system tools may be patched."; fi
BA=$(nvram boot-args 2>/dev/null | cut -f2-); [ -n "$BA" ] && warn "Custom boot-args set: $BA"
for t in /usr/sbin/ioreg /usr/sbin/system_profiler /usr/bin/csrutil; do
  codesign --verify -R='anchor apple' "$t" 2>/dev/null || red "$t is not signed by Apple."
done
[ -n "$SER_IO" ] && [ -n "$SERIAL" ] && [ "$SER_IO" != "$SERIAL" ] && red "Serial number differs between two system sources."
[ -z "$SERIAL" ] && red "No serial number: logic board may have been reworked."

if [ $NRED -gt 0 ]; then K_SYS="✗Possibly modified: readings may be false"
elif [ $NWARN -gt 0 ]; then K_SYS="!Custom startup settings: ask why"
else K_SYS="✓Not modified: readings come from genuine Apple tools"; fi

# ---------- factory record (stored outside the user-erasable volume) ----------
HWV=/System/Volumes/Hardware
FD=$HWV/FactoryData/System/Library/Caches/com.apple.factorydata
MFG=""; MFGSRC=""; ACT=""; K_SCR="?Could not confirm if original"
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
    if echo "$FACTP" | grep -qxF "$LIVEP"; then ok "Display is the one fitted at the factory."; K_SCR="✓Original: matches the factory record"
    else warn "Display ID differs from factory record: screen was probably replaced."; K_SCR="!Probably replaced: does not match the factory record"; fi
  else info "Could not confirm whether display is original on this model."; fi
fi
# Fallback: volumes created at the factory. An erase keeps them, a DFU restore may not.
if [ -z "$MFG" ]; then for f in "$HWV" /System/Volumes/iSCPreboot; do
  MFG=$(birth "$f"); [ -n "$MFG" ] && { MFGSRC="factory volume timestamp, less certain"; break; }; done; fi
U=$HWV/MobileActivation/ucrt/ucrt.pem
if [ -f "$U" ]; then
  AD=$(sed 's/\(-----END CERTIFICATE-----\).*/\1/' "$U" | openssl x509 -noout -startdate 2>/dev/null | cut -d= -f2)
  [ -n "$AD" ] && ACT=$(date -juf '%b %d %T %Y %Z' "$AD" +%s 2>/dev/null)
fi
ACTB=$(plutil -p $HWV/MobileActivation/internal/data_ark.plist 2>/dev/null | awk -F'"' '/"-LastActivated"/{print $4}')
SETUP=$(birth /var/db/.AppleSetupDone)

# ---------- SSD ----------
base64 -D > "$TMP/s.gz" <<'B64'
H4sIAAAAAAACA+2dfXAU5RnA371LwoUkCCTAgSAHfgEqoZBLwA+4cEk0AknYBKRoXTZ7m9yZ4zbu7pFcacdDlGkZ6uScaNPqKNaK
JOpIW9oZtSoDDKRTHRAqxmqZgHTIVJ3RWDGH0PR5d99LNpuE+If/+fxmnnmfj3ef9/t9zz+Cxy5+/r9sQjgCOEByQZozCHmUeKiL
TAe5C0QQqorvLN1YyleSYXBkbGieLo7mqSndUDPC9z7bB8xOtwgx+qHLzfpgNXu+4xlmvnDaoO2w5k0jcaspCJoerdVGzXd7lpnv
gMW25nOxfNlD8glBOdwoqyPku8TydVnsK/dP0nQ1FKkfpX//YIu3iBu0rThs0yoI0UhTKBIQQpE6ZYR8aRPMfBsstmOMde0x8pQU
1xQL/sqK6prU+g1ZV1vpZEJzTzTHWWcd6Gj5dlv2h/MK/RKEekUfYg/Nt5vlW8Tiu235Mli/Rh6nJRC3jTM++jjNfoRFQYttrlXC
QqOujpovbrGt/RoHMnXIuAKiLtrHaUnH8rkstnOM9TTP++ryilWlJeWpvXHANk52IPa5Bs+w9R6YC00tYvXoPE6EstMS7wL7AHzQ
dtBcAzo/bnpeD5p96DtMyDxwwvEgVWT4nqYy7Qrj2ATf3zCCH7azcbPRY5If1dT8cKg2PxALB1j8ataPdfPu+2X+zbcuf+HvRw/X
Lzg/bjH7zhwj9Mp5taGbc+l7YIFtv8yD8bvZ/WMlm50t98CeyOVo1vzqmKbLm/NXh2pVUY3ll6niZrlJURu0/PLKVSF9YV3Kkb9e
VrWQEtHyi83QQN6gJW+m43m4yp+8Ul6/osplSjQCGwjSjdzA0DqsnaWWdpzzKtON/qfmEsRscuHKhTCvoVpz3Dew+ek8aO7F+cym
602ZxWzPUUJavsuDMgqXlNfbL9Zz7X2Co/3CPc72/1amtV/emt5+2c8l+p2Z78G6tLhEX9LF+ZJ7nTP6+vPJa0vAp230JQugbL3f
l4SlO8GBnHXmdnzizOvI4Ejr107SYffDsFu/Ar+Rc50v6YCcc0AHSTggZuhxkuh2Tumg31wmpPXsn0gC8vBnwDcN6mwipMAH9seE
5HXn+17LBB9swoILqbxrfclc2r/TSxJ5kN8L+p8dXOJiepz/Nv/JE1vnvNR7W82R3q0L/t37TU6cf/rWx088PWN378ydH/d+vKGn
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
B64
gunzip -c "$TMP/s.gz" > "$TMP/s" 2>/dev/null; chmod +x "$TMP/s"
# macOS lets one process at a time read SMART, so retry if something else holds it.
for _ in 1 2 3 4 5 6 7 8 9 10; do "$TMP/s" > "$TMP/smart" 2>/dev/null && break; sleep "0.$((RANDOM%5+1))"; done
sv() { sed -n "s/^$1=//p" "$TMP/smart"; }
S_USED=$(sv used); S_W=$(sv written_gb); S_R=$(sv read_gb); S_H=$(sv power_on_hours); S_PC=$(sv power_cycles)
S_US=$(sv unsafe_shutdowns); S_ERR=$(sv media_errors); S_CW=$(sv critical_warning); S_SP=$(sv spare)
DSM=$(diskutil info disk0 2>/dev/null | sed -nE 's/^ *SMART Status: *//p')
DISK=$(diskutil info disk0 2>/dev/null | sed -nE 's/^ *Disk Size: *([^(]*[^ (]).*/\1/p')

# ---------- battery ----------
CYC=$(bv CycleCount); DES=$(bv DesignCapacity); RAW=$(bv AppleRawMaxCapacity); NOM=$(bv NominalChargeCapacity)
VOLT=$(bv Voltage); BSER=$(sed -nE 's/^[ |]*"(Serial|BatterySerialNumber)" = "(.*)"/\2/p' "$TMP/batt" | head -1)
UIH=$(js pw sppower_battery_health_maximum_capacity | tr -dc 0-9); BCOND=$(js pw sppower_battery_health)
HASB=0; num "$CYC" && num "$DES" && [ "$DES" -gt 0 ] && HASB=1
LOWCYC=0
[ -z "$NOM" ] && NOM=$RAW
HEALTH=""; [ $HASB = 1 ] && num "$NOM" && HEALTH=$((NOM*100/DES))
HRAW=$HEALTH; [ $HASB = 1 ] && [ -z "$HEALTH" ] && num "$UIH" && HEALTH=$UIH  # fallback: figure shown by macOS
# Older 17-char Apple part serials: site(3) year(1) week(2) weekday(1). Newer ones are random, so range-check.
BMFG=""
if echo "$BSER" | grep -qE '^[A-Z0-9]{3}[0-9](0[1-9]|[1-4][0-9]|5[0-3])[1-7][A-Z0-9]{10}$'; then
  Y1=$(echo "$BSER" | cut -c4); W1=$(echo "$BSER" | cut -c5-6); YN=$(date +%Y); BY=$((YN/10*10+Y1)); [ $BY -gt "$YN" ] && BY=$((BY-10))
  BMFG=$(( $(date -juf %Y%m%d%H%M%S "${BY}0101000000" +%s) + (10#$W1-1)*604800 ))
  [ $BMFG -gt $NOW ] && BMFG=""
fi

# Running-time counters inside the battery's gauge chip. The unit is only certain when the two agree:
# one temperature sample per 225 s, so 16 samples per operating hour.
gv() { grep -oE "\"$1\" ?= ?[0-9]+" "$TMP/battl" | head -1 | grep -oE '[0-9]+$'; }
G_HRS=$(gv TotalOperatingTime); G_SMP=$(gv TemperatureSamples); G_LQ=$(gv CycleCountLastQmax)
G_CHIP=$(sed -nE 's/^[ |]*"DeviceName" = "(.*)"/\1/p' "$TMP/batt" | head -1)

# ---------- company record cached by Setup Assistant (readable without sudo) ----------
CC=/var/db/ConfigurationProfiles/Settings; ABM=""; ABMF=""
for f in "$CC/.cloudConfigNoActivationRecord" "$CC/.cloudConfigRecordNotFound"; do [ -e "$f" ] && ABM=no && ABMF=$f; done
for f in "$CC/.cloudConfigHasActivationRecord" "$CC/.cloudConfigRecordFound"; do [ -e "$f" ] && ABM=yes && ABMF=$f; done
ABMD=""; [ -n "$ABMF" ] && ABMD=$(stat -f %m "$ABMF" 2>/dev/null)

# ---------- kernel panics in saved logs ----------
DR=/Library/Logs/DiagnosticReports; PANICS=""; PLAST=""
if [ -r "$DR" ] && [ -x "$DR" ]; then
  find "$DR" -type f -iname '*panic*' -exec stat -f %m {} + 2>/dev/null | sort -n > "$TMP/panics"
  PANICS=$(($(wc -l < "$TMP/panics"))); PLAST=$(tail -1 "$TMP/panics")
fi

# ---------- built-in devices macOS can see ----------
system_profiler -json SPCameraDataType SPAudioDataType SPBluetoothDataType SPThunderboltDataType > "$TMP/dev" 2>/dev/null
case "$NAME" in MacBook*) LAPTOP=1;; *) LAPTOP=0;; esac
aud() { awk -v k="coreaudio_device_$1" '/"_name"/{h=0} index($0,k){h=1} /device_type_builtin/&&h{print "yes"; exit}' "$TMP/dev"; }
DEV_SPK=$(aud output); DEV_MIC=$(aud input)
DEV_CAM=$(grep -qE '"spcamera_model-id" : "(FaceTime|MacBook|iMac|Built)' "$TMP/dev" && echo yes)
DEV_WIFI=$(networksetup -listallhardwareports 2>/dev/null | grep -q 'Port: Wi-Fi' && echo yes)
DEV_BT=$(grep -q '"controller_state"' "$TMP/dev" && echo yes)
DEV_TID=$(bioutil -rs 2>/dev/null | grep -q 'functionality: 1' && echo yes)
DEV_PAD=$(grep -q 'AppleMultitouchTrackpad' "$TMP/io" && echo yes)
DEV_TB=$(($(grep '"receptacle_id_key"' "$TMP/dev" | sort -u | wc -l)))

# ---------- age ----------
# Model release month: last-resort upper limit on age when no build date is readable.
case "$MODEL" in
  MacBookAir10,1|MacBookPro17,1|Macmini9,1) REL=202011;; iMac21,[12]) REL=202104;; MacBookPro18,*) REL=202110;;
  Mac13,[12]) REL=202203;; Mac14,7) REL=202206;; Mac14,2) REL=202207;; Mac14,[3569]|Mac14,10|Mac14,12) REL=202301;;
  Mac14,8|Mac14,1[345]) REL=202306;; Mac15,12|Mac15,13) REL=202403;; Mac15,14|Mac16,9|Mac16,12|Mac16,13) REL=202503;;
  Mac15,*) REL=202310;; Mac16,*) REL=202411;; Mac17,2) REL=202510;; *) REL="";; esac
AGED=""
if [ -n "$MFG" ]; then AGED=$(( (NOW-MFG)/86400 ))
elif [ -n "$REL" ]; then RELT=$(date -juf %Y%m%d%H%M%S "${REL}01000000" +%s); AGED=$(( (NOW-RELT)/86400 )); fi
[ "${AGED:-1}" -lt 1 ] && AGED=1
# Activation is re-issued after an erase, so only trust it as start of use when it is not recent.
USED=$AGED; USESRC="since manufacture (upper bound)"; [ -z "$MFG" ] && USESRC="since model release (upper bound)"
if [ -n "$ACT" ] && [ $((NOW-ACT)) -gt 7776000 ]; then USED=$(( (NOW-ACT)/86400 )); USESRC="since activation on $(day "$ACT")"; fi
yrs() { calc "%.1f years" "$1/365.25"; }
CLOCK="" # battery running time in days, only when both counters agree
GAP=0
if num "$G_HRS" && num "$G_SMP" && [ "$G_HRS" -gt 0 ] && [ "$G_SMP" -ge 500 ]; then
  GAP=$(( (G_SMP*100/16 - G_HRS*100) / G_HRS )); GAP=${GAP#-}; [ $GAP -le 5 ] && CLOCK=$((G_HRS/24))
elif [ -n "$MFG" ]; then
  # Only one counter: its unit is a guess, so use it only when it lands on the Mac's age.
  ONE=""; if num "$G_HRS" && [ "$G_HRS" -gt 0 ]; then ONE=$((G_HRS/24)); elif num "$G_SMP" && [ "$G_SMP" -ge 500 ]; then ONE=$((G_SMP/384)); fi
  if [ -n "$ONE" ]; then D=$((AGED-ONE)); [ ${D#-} -le 180 ] && CLOCK=$ONE; fi
fi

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
elif [ -n "$AGED" ]; then row "Manufactured" "not readable; model released $(date -r "$RELT" '+%b %Y')"
else row "Manufactured" "not readable; check serial at checkcoverage.apple.com"; fi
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
  if [ -n "$HRAW" ]; then row "Health from raw capacity" "$HRAW%  ($NOM of $DES mAh)"; else row "Health from raw capacity" "not provided by this battery chip"; fi
  row "Full charge now" "${RAW:-n/a} mAh"
  row "Battery serial" "$(hide "$BSER")"
  [ -n "$CLOCK" ] && row "Battery clock" "$(yrs "$CLOCK") running  (from the battery chip)"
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
else row "Wear data" "not readable; basic status: ${DSM:-unknown}"; fi

head1 "BUILT-IN DEVICES"
MISSING=""
dev() { row "$1" "$([ -n "$2" ] && echo found || echo "NOT FOUND")"; [ -z "$2" ] && MISSING="$MISSING${MISSING:+, }$1"; }
dev "Wi-Fi" "$DEV_WIFI"; dev "Bluetooth" "$DEV_BT"; dev "Speakers" "$DEV_SPK"
if [ $LAPTOP = 1 ]; then dev "Microphone" "$DEV_MIC"; dev "Camera" "$DEV_CAM"; dev "Trackpad" "$DEV_PAD"; dev "Touch ID" "$DEV_TID"; fi
row "Thunderbolt / USB4 ports" "$DEV_TB"
if [ -n "$MISSING" ]; then warn "Not detected: $MISSING. Broken, disconnected or switched off."
else ok "All expected built-in devices detected (not proof that they work well)."; fi

# ---------- analysis: SSD ----------
if [ -n "$S_W" ]; then
  if [ "$S_CW" != 0 ]; then red "SSD reports a critical warning. Do not buy."; lose 50; fi
  if [ "$S_ERR" -gt 0 ]; then red "SSD has $S_ERR media errors. SSD is soldered on most Macs."; lose 30; fi
  if   [ "$S_USED" -ge 80 ]; then red "SSD ${S_USED}% worn."; lose 40
  elif [ "$S_USED" -ge 40 ]; then warn "SSD ${S_USED}% worn."; lose 20
  elif [ "$S_USED" -ge 15 ]; then info "SSD ${S_USED}% worn: noticeable use, long life left."; lose 7
  else ok "SSD wear low (${S_USED}%)."; fi
  [ -n "$AGED" ] && [ "$S_H" -gt $((AGED*24+4392)) ] && red "SSD hours exceed the machine's age: build date or SMART data is false."
  if [ -n "$MFG" ] && [ "$AGED" -gt 365 ] && [ "$S_W" -lt 500 ]; then
    warn "SSD almost unused on a $(yrs "$AGED") old Mac: barely used, or SSD/logic board replaced. Ask."; fi
else
  case "$DSM" in Verified) info "SSD wear not readable. macOS reports basic SSD status as Verified.";;
    Failing) red "macOS reports the SSD is failing. Do not buy."; lose 50;; esac
  warn "No SSD data, so battery claims cannot be cross-checked."; fi

# ---------- analysis: battery, including tampering ----------
if [ $HASB = 1 ]; then
  H=${HEALTH:-100}
  if   [ "$H" -lt 80 ]; then warn "Battery at ${H}%: below Apple's 80% service line. Budget for replacement."; lose 25
  elif [ "$H" -lt 87 ]; then info "Battery at ${H}%: replacement likely within a year or two."; lose 20
  elif [ "$H" -lt 93 ]; then lose 5; fi
  if [ "$CYC" -ge 1000 ]; then warn "Cycle count past rated life."; lose 15; elif [ "$CYC" -ge 600 ]; then lose 8; fi
  [ "$CYC" -ge 60 ] && [ "$CYC" -le 700 ] && [ "$H" -lt $((97-CYC/50)) ] && info "Battery aging faster than Apple's rating (80% at 1000 cycles): $((100-H))% lost in $CYC cycles. Heat or age, common."
  case "$BCOND" in *[Ss]ervice*|*[Rr]eplace*|*[Pp]oor*|*[Ff]air*) warn "macOS asks for battery service."; lose 10;; esac
  T0=$((NRED+NWARN)); RED0=$NRED; K_BAT="?Could not confirm if original"
  if num "$UIH" && [ -n "$HEALTH" ]; then D=$((UIH-HEALTH)); [ "$HEALTH" -gt 100 ] && D=$((UIH-100)); D=${D#-}
    [ "$D" -gt 7 ] && red "macOS health (${UIH}%) and raw capacity (${HEALTH}%) disagree by $D points: tampered or uncalibrated battery."; fi
  [ "$H" -gt 112 ] && red "Capacity ${H}% of design is not credible: rewritten battery chip."
  [ "$CYC" -ge 300 ] && [ "$H" -ge 99 ] && red "$CYC cycles with ${H}% health is not credible: capacity was probably reset."
  [ "$CYC" -lt 60 ] && [ "$H" -lt 85 ] && red "Only $CYC cycles but ${H}% health: cycle count was probably reset."
  # Is this the battery the Mac was built with? Compare its serial date and its internal clock with the Mac.
  SER_D=""; CLK_D=""
  if [ -n "$MFG" ]; then
    [ -n "$BMFG" ] && SER_D=$(( (BMFG-MFG)/86400 ))
    [ -n "$CLOCK" ] && CLK_D=$((AGED-CLOCK))
  fi
  if [ -n "$SER_D" ] && [ "$SER_D" -gt 60 ]; then warn "Battery made about $((SER_D/30)) months after the Mac: replaced. Ask for the Apple invoice."; K_BAT="!Replaced: made about $((SER_D/30)) months after the Mac"
  elif [ -n "$CLK_D" ] && [ "$CLK_D" -gt 180 ]; then
    warn "Battery clock shows only $(yrs "$CLOCK") of running on a $(yrs "$AGED") old Mac: battery replaced or its chip reset. Ask for the Apple invoice."
    K_BAT="!Replaced or reset: its clock shows only $(yrs "$CLOCK")"
  elif { [ -n "$SER_D" ] && [ "$SER_D" -lt -400 ]; } || { [ -n "$CLK_D" ] && [ "$CLK_D" -lt -400 ]; }; then
    warn "Battery is over a year older than the Mac: possibly a transplanted pack."; K_BAT="!Possibly from another Mac: over a year older than this one"
  elif [ -n "$CLK_D" ]; then ok "Battery clock ($(yrs "$CLOCK")) matches the Mac's age: consistent with original battery."
    K_BAT="✓Looks original: its clock ($(yrs "$CLOCK")) matches the Mac's age"
  elif [ -n "$SER_D" ]; then ok "Battery date fits Mac build date: consistent with original battery."
    K_BAT="✓Looks original: made around the same time as the Mac"
  elif [ -z "$MFG" ] && [ -n "$CLOCK" ]; then info "Battery has been running for $(yrs "$CLOCK"). The Mac is probably at least that old."
  elif [ -n "$E_LO" ] && [ $((CYC*14)) -lt "$E_LO" ]; then LOWCYC=1  # last fallback: under a cycle per two weeks of SSD use
    warn "Battery age not readable, and $CYC cycles is low for the use the SSD shows ($EST): battery replaced, count reset, or mostly plugged in."
  elif [ -n "$E_LO" ]; then info "Battery age not readable, so originality not confirmed. Its cycle count is plausible for the use the SSD shows."
  else info "Battery age not readable: originality not confirmed."; fi
  if [ "$G_CHIP" = bq40z651 ] && [ "$GAP" -ge 20 ]; then
    red "Two clocks inside the battery chip disagree by ${GAP}%: chip data was probably rewritten."; fi
  if num "$G_LQ" && [ "$G_LQ" -gt "$CYC" ]; then
    red "Battery was last calibrated at cycle $G_LQ but now claims $CYC cycles: cycle count was rolled back."; fi
  if [ $LOWCYC = 0 ] && [ -n "$S_W" ] && [ "$CYC" -lt 60 ] && { [ "$S_H" -gt 800 ] || [ "$S_W" -gt 20000 ]; }; then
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
  if [ $NRED -gt $RED0 ]; then BATSUS=1
  elif [ $((NRED+NWARN)) -gt $T0 ]; then case "$K_BAT" in !*) ;; *) K_BAT="!Questionable: cycle count does not fit the SSD's use";; esac; fi
  [ $((NRED+NWARN)) = $T0 ] && ok "No sign of battery tampering in cross-checks."
fi

# ---------- ownership locks ----------
RED0=$NRED
case "$ALOCK" in *enabled*) red "Activation Lock is ON. Seller must sign out of iCloud and erase before you pay.";;
  *disabled*) ok "Activation Lock off.";; *) warn "Activation Lock state unknown: check System Settings.";; esac
ENR=$(profiles status -type enrollment 2>/dev/null)
if echo "$ENR" | grep -qE ': Yes'; then red "Managed by a company or school (MDM). It can be locked remotely. Do not buy."
else info "Not currently enrolled in company management."; fi
case "$ABM" in
  yes) red "Setup record says a company or school owns this Mac. It can lock itself after an erase. Do not buy.";;
  no) info "Apple had no company record for this Mac${ABMD:+ when last checked on $(day "$ABMD")}. The erase test confirms it for today.";;
esac
if [ "$(id -u)" = 0 ]; then
  DEP=$(profiles show -type enrollment 2>&1)
  if echo "$DEP" | grep -qE 'ConfigurationURL|OrganizationName'; then red "Apple lists this Mac as owned by an organisation. Do not buy."
  else info "Apple enrollment lookup returned no organisation (needs internet to be meaningful)."; fi
else info "Run with sudo + internet to ask Apple again about company ownership."; fi

if [ $NRED -gt $RED0 ]; then K_LOCK="✗LOCKED OR COMPANY-OWNED: do not buy as is"
else case "$ALOCK" in *disabled*) K_LOCK="✓No iCloud lock or company management found";; *) K_LOCK="?iCloud lock could not be checked";; esac; fi

# ---------- crash history ----------
if [ -z "$PANICS" ]; then info "Crash logs not readable from this account (needs an admin user)."
elif [ "$PANICS" -ge 3 ]; then warn "$PANICS kernel panic logs, latest $(day "$PLAST"): possible hardware fault. Run Apple Diagnostics."
elif [ "$PANICS" -gt 0 ]; then info "$PANICS kernel panic log(s), latest $(day "$PLAST"). An occasional one is usually software."
else ok "No kernel panics in saved logs (an erase clears these)."; fi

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
    if [ $JUMP = 1 ] || [ $LOWV = 1 ]; then red "Charge fell suddenly or voltage sagged under load: real capacity is lower than claimed."; lose 20; BATSUS=1
    elif [ "$P0" -gt 80 ]; then info "Load test: voltage held, but it started at ${P0}%, where weak batteries still look fine. Repeat at 30-60%."
    else ok "Load test: smooth discharge, voltage held."; fi
  fi
fi

# ---------- optional SSD speed test ----------
if [ $SPEED = 1 ]; then
  head1 "SSD SPEED"
  SPD=/private/tmp; FREE=$(df -m "$SPD" | awk 'NR==2{print $4}')
  if ! num "$FREE" || [ "$FREE" -lt 5000 ]; then row "Not run" "needs 5 GB of free space"
  else
    printf '  Measuring SSD speed...\n' >&3
    SPF=$(mktemp "$SPD/mac-check.XXXXXX")
    mbs() { sed -nE 's/.*\(([0-9]+) bytes\/sec.*/\1/p' | awk '{printf "%d", $1/1000000}'; }
    WR=$(dd if=/dev/zero of="$SPF" bs=16m count=64 oflag=direct 2>&1 | mbs)
    RD=$(dd if="$SPF" of=/dev/null bs=16m iflag=direct 2>&1 | mbs); rm -f "$SPF"; SPF=""
    if num "$WR" && num "$RD"; then
      row "Write / read" "$WR / $RD MB/s  (1 GB, single stream)"
      if [ "$WR" -lt 300 ] || [ "$RD" -lt 300 ]; then warn "SSD is unusually slow ($WR / $RD MB/s). Close other apps and repeat; if still slow, suspect a fault."
      else ok "SSD speed normal in a quick test."; fi
    else row "Result" "could not be measured"; fi
  fi
fi

# ---------- optional by-hand hardware test ----------
if [ $HANDS = 1 ]; then
  head1 "TESTED BY HAND"
  if ! { : < /dev/tty; } 2>/dev/null; then row "Not run" "needs an interactive Terminal"
  else
    ask() { # name, instruction, points lost on failure
      local a; while :; do printf '\n  %s%s%s: %s\n  Works? [y]es / [n]o / [s]kip: ' "$B" "$1" "$N" "$2" > /dev/tty
        read -r a < /dev/tty || a=s
        case "$a" in [yY]*) row "$1" "OK"; HOK=$((HOK+1)); return;; [nN]*) row "$1" "FAILED"; warn "$1 failed the by-hand test."; lose "$3"; return;;
          [sS]*) row "$1" "skipped"; HSKIP="$HSKIP${HSKIP:+, }$1"; return;; esac; done; }
    HOK=0; HSKIP=""
    cat > "$TMP/hardware-test.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>mac-check hardware test</title>
<style>
body{font:15px -apple-system,sans-serif;margin:0 auto;padding:24px;max-width:900px;background:#fff;color:#111}
h1{font-size:24px;margin:0}h2{font-size:17px;margin:28px 0 6px}p{margin:0 0 10px;color:#555}
button{font:inherit;padding:8px 14px;margin:0 8px 8px 0;border:1px solid #888;border-radius:8px;background:#f4f4f4;color:#111}
.r{display:flex;gap:5px;margin-bottom:5px}.k{flex:1;padding:11px 0;text-align:center;font-size:12px;border:1px solid #bbb;border-radius:6px}
.k.on{background:#1a7f37;color:#fff;border-color:#1a7f37}canvas{border:1px solid #888;border-radius:8px;width:100%;height:220px;display:block}
#s{display:none;position:fixed;inset:0;cursor:none}
</style>
<h1>Hardware test</h1><p>Works offline. Nothing is recorded or sent. Answer the questions in Terminal afterwards.</p>
<h2>1. Keyboard</h2><p>Press every key once; each turns green. <b id="n"></b> Check the top row, fn and Touch ID by hand.</p><div id="kb"></div>
<h2>2. Screen</h2><p>Click or press Space for the next colour, Esc to leave. Look for dots, lines, stains and uneven light.</p><button id="go">Start screen test</button>
<h2>3. Speakers</h2><p>Each side should be clear, with no buzz or crackle.</p><button data-p="-1">Left</button><button data-p="1">Right</button><button data-p="0">Both</button>
<h2>4. Trackpad</h2><p>Draw across the whole box, click in every corner, right-click, scroll with two fingers.</p><canvas id="c" width="1700" height="440"></canvas><p id="t"></p>
<div id="s"></div>
<script>
const rows=["Escape:esc","Backquote:` Digit1:1 Digit2:2 Digit3:3 Digit4:4 Digit5:5 Digit6:6 Digit7:7 Digit8:8 Digit9:9 Digit0:0 Minus:- Equal:= Backspace:delete",
"Tab:tab KeyQ:Q KeyW:W KeyE:E KeyR:R KeyT:T KeyY:Y KeyU:U KeyI:I KeyO:O KeyP:P BracketLeft:[ BracketRight:] Backslash:\\",
"CapsLock:caps KeyA:A KeyS:S KeyD:D KeyF:F KeyG:G KeyH:H KeyJ:J KeyK:K KeyL:L Semicolon:; Quote:' Enter:return",
"ShiftLeft:shift KeyZ:Z KeyX:X KeyC:C KeyV:V KeyB:B KeyN:N KeyM:M Comma:, Period:. Slash:/ ShiftRight:shift",
"ControlLeft:ctrl AltLeft:option MetaLeft:cmd Space:space MetaRight:cmd AltRight:option ArrowLeft:← ArrowUp:↑ ArrowDown:↓ ArrowRight:→"];
const $=i=>document.getElementById(i),K={};
rows.forEach(r=>{const d=document.createElement("div");d.className="r";r.split(" ").forEach(x=>{const i=x.indexOf(":"),e=document.createElement("div");
e.className="k";e.textContent=x.slice(i+1);K[x.slice(0,i)]=e;d.append(e)});$("kb").append(d)});
const left=()=>{const n=Object.values(K).filter(e=>!e.classList.contains("on")).length;$("n").textContent=n?"Keys left: "+n+".":"All keys work."};left();
const C=["#fff","#000","#f00","#0f0","#00f","#808080","linear-gradient(90deg,#000,#fff)"];let ci=-1;
const show=()=>{if(ci<0||ci>=C.length){ci=-1;$("s").style.display="none";if(document.fullscreenElement)document.exitFullscreen()}else{$("s").style.display="block";$("s").style.background=C[ci]}};
$("go").onclick=()=>{ci=0;show();document.documentElement.requestFullscreen?.().catch(()=>{})};
$("s").onclick=()=>{ci++;show()};
document.addEventListener("fullscreenchange",()=>{if(!document.fullscreenElement&&ci>=0){ci=-1;show()}});
addEventListener("keydown",e=>{if(ci>=0){e.preventDefault();ci=e.code==="Escape"?-1:ci+1;show();return}
if(!e.metaKey||e.code.startsWith("Meta"))e.preventDefault();K[e.code]?.classList.add("on");left()});
addEventListener("keyup",e=>{if(ci<0){K[e.code]?.classList.add("on");left()}});
let A;document.querySelectorAll("[data-p]").forEach(b=>b.onclick=()=>{A=A||new AudioContext();const o=A.createOscillator(),g=A.createGain(),p=A.createStereoPanner(),t=A.currentTime;
p.pan.value=+b.dataset.p;g.gain.value=.25;o.frequency.setValueAtTime(120,t);o.frequency.exponentialRampToValueAtTime(4000,t+3);o.connect(g).connect(p).connect(A.destination);o.start();o.stop(t+3)});
const c=$("c"),x=c.getContext("2d"),T={click:0,"right-click":0,scroll:0};const at=e=>{const r=c.getBoundingClientRect();return[(e.clientX-r.left)*c.width/r.width,(e.clientY-r.top)*c.height/r.height]};
const say=()=>$("t").textContent=Object.entries(T).map(([k,v])=>k+": "+v).join("   ");say();
c.onmousemove=e=>{x.fillStyle="#0a5cc2";x.beginPath();x.arc(...at(e),7,0,7);x.fill()};
c.onclick=e=>{T.click++;x.fillStyle="#c2410c";x.beginPath();x.arc(...at(e),18,0,7);x.fill();say()};
c.oncontextmenu=e=>{e.preventDefault();T["right-click"]++;say()};
c.addEventListener("wheel",e=>{e.preventDefault();T.scroll++;say()},{passive:false});
</script>
HTML
    if [ $LAPTOP = 1 ]; then
      open "$TMP/hardware-test.html" 2>/dev/null
      printf '\n  A test page has opened in the browser. Do each test, then answer here.\n' > /dev/tty
      ask Keyboard "every key turned green, none sticks or repeats" 15
      ask Screen "no dots, lines, stains or uneven light" 25
      ask Speakers "left and right both clear" 10
      ask Trackpad "draws everywhere, clicks in every corner, is flat (a raised trackpad means a swollen battery)" 20
      open -a "Photo Booth" 2>/dev/null
      ask "Camera and mic" "in Photo Booth, record a short video; picture and sound are clear" 10
      ask "Touch ID" "lock with Ctrl-Cmd-Q, unlock with a finger (seller must have one registered)" 10
      ask Hinge "opens smoothly and holds at any angle" 10
    else
      afplay /System/Library/Sounds/Glass.aiff 2>/dev/null
      ask Speakers "you heard a clear chime" 5
    fi
    ask Ports "charger or a USB device works in every port, both ways up" 15
    [ -n "$HSKIP" ] && info "Skipped by-hand tests: $HSKIP."
    [ $HOK -gt 0 ] && ok "$HOK by-hand hardware test(s) passed."
  fi
fi

# ---------- report ----------
exec 1> "$TMP/report"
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
[ $BATSUS = 1 ] && K_BAT="✗SUSPICIOUS: signs of tampering or a bad battery"
key() { # label, mark + text
  [ -z "$2" ] && return; local c=""; case "$2" in ✓*) c=$G;; !*) c=$Y;; ✗*) c=$B$R;; esac
  local m; for m in ✓ ! ✗ "?"; do case "$2" in "$m"*) sum "$1" "$c$m ${2#"$m"}$N";; esac; done; }
sum() { printf '  %-16s %s\n' "$1" "$2"; }
printf '\n  %sMAC-CHECK REPORT%s  %s%s%s\n' "$B" "$N" "$D0" "$(date '+%d %b %Y, %H:%M')" "$N"
printf '  %s\n' "$NAME, $CHIP, $MEM memory, ${DISK:-unknown} storage"
printf '  %s\n\n  %s%s%s\n\n' "$RULE" "$([ $NRED -gt 0 ] && echo "$INV")$B$VC" "$V" "$N"
# Anything suspicious comes straight after the verdict.
if [ $((NRED+NWARN)) -gt 0 ]; then
  { list "RED FLAGS" "$REDS" "✗" "$R"; list "ASK THE SELLER" "$WARNS" "!" "$Y"; } | sed 1d
  printf '\n  %s\n\n' "$RULE"
fi
printf '  %sKEY CHECKS%s\n' "$B" "$N"
key "Battery" "$K_BAT"; key "Display" "$K_SCR"; key "Locks" "$K_LOCK"; key "macOS" "$K_SYS"
echo
[ $SCORED = 1 ] && sum "Condition" "$(bar $COND "$(if [ $NRED -gt 0 ]; then echo "$R"; else level $COND 70 50; fi)")  $COND/100  $C"
[ -n "$HEALTH" ] && sum "Battery health" "$(bar "$HEALTH" "$(level "$HEALTH" 87 80)")  $HEALTH%  $CYC cycles"
if [ -n "$S_USED" ]; then L=$((100-S_USED)); [ $L -lt 0 ] && L=0
  sum "SSD life left" "$(bar $L "$(level $L 60 20)")  $L%  $(calc %.1f "$S_W/1000") TB written"; fi
[ -n "$MFG" ] && sum "Age" "$(yrs "$AGED"), made $(day "$MFG")"
[ -z "$MFG" ] && [ -n "$AGED" ] && sum "Age" "at most $(yrs "$AGED") (build date not readable)"
sum "First used" "$FIRST"
[ -n "$E_LO" ] && sum "Estimated use" "$EST${USAGE:+, $USAGE for its age}"
printf '\n  %s\n' "$RULE"
list "GOOD TO KNOW" "$INFOS" "•" ""
list "CHECKS PASSED" "$OKS" "✓" "$G"
printf '\n  %s\n' "$RULE"
cat "$TMP/details"
printf '\n  %s\n' "$RULE"
list "STILL CHECK BY HAND" "Serial matches the case engraving and checkcoverage.apple.com.
Seller erases the Mac in front of you, and it sets up over Wi-Fi with no lock or company screen.
Body, screws and ports show no dents, liquid marks or opening.$([ $HANDS = 0 ] && printf '\nKeyboard, screen, speakers, camera, ports: run again with --test-hardware.')
" "☐" ""
printf '\n  %sCondition is a rule-of-thumb score: battery, SSD, and any by-hand tests you ran.%s\n\n' "$D0" "$N"
exec 1>&3 3>&-
cat "$TMP/report"

# ---------- optional PDF ----------
if [ -n "$SAVE" ]; then
  sed $'s/\e\\[[0-9;]*m//g' "$TMP/report" > "$TMP/plain"
  cat > "$TMP/pdf.js" <<'JS'
// Runs in osascript (JavaScript for Automation), which every Mac has: text report in, PDF out.
ObjC.import('AppKit');
function run(a) {
  const lines = $.NSString.stringWithContentsOfFileEncodingError(a[0], 4, null).js.split('\n');
  const font = $.NSFont.fontWithNameSize('Menlo', 10), bold = $.NSFont.fontWithNameSize('Menlo-Bold', 10);
  const rgb = (r, g, b) => $.NSColor.colorWithSRGBRedGreenBlueAlpha(r, g, b, 1);
  const black = rgb(.1, .1, .1), green = rgb(.1, .5, .2), red = rgb(.8, .1, .1), amber = rgb(.7, .4, 0);
  const v = $.NSTextView.alloc.initWithFrame($.NSMakeRect(0, 0, 640, 100));
  v.setTextContainerInset($.NSMakeSize(24, 24)); v.setDrawsBackground(true); v.setBackgroundColor($.NSColor.whiteColor);
  v.setString(lines.join('\n'));
  let at = 0;
  for (const l of lines) {
    let c = black, f = font;
    if (/✗|^  (STOP|POOR|RED FLAGS)/.test(l)) c = red; else if (/^    !|^  (Battery|Display|Locks|macOS) +!|^  (ASK|WORN|NOT ENOUGH)/.test(l)) c = amber;
    else if (/✓|^  (LOOKS GOOD|CHECKS PASSED)/.test(l)) c = green;
    if (/^  (MAC-CHECK|LOOKS GOOD|STOP|ASK FIRST|POOR COND|WORN:|NOT ENOUGH)|^  [A-Z][A-Z -]+( \(.*)?$/.test(l)) f = bold;
    const range = $.NSMakeRange(at, l.length); at += l.length + 1;
    v.setFontRange(f, range); v.setTextColorRange(c, range);
  }
  v.layoutManager.ensureLayoutForTextContainer(v.textContainer);
  const h = v.layoutManager.usedRectForTextContainer(v.textContainer).size.height + 48;
  v.setFrame($.NSMakeRect(0, 0, 640, h));
  if (!v.dataWithPDFInsideRect(v.bounds).writeToFileAtomically(a[1], true)) throw new Error('cannot write');
}
JS
  OUT="$SAVE/mac-check-$(date +%Y%m%d-%H%M%S)"
  if osascript -l JavaScript "$TMP/pdf.js" "$TMP/plain" "$OUT.pdf" >/dev/null 2>&1; then echo "  Saved $OUT.pdf"
  elif cp "$TMP/plain" "$OUT.txt"; then echo "  PDF failed; saved text to $OUT.txt"; else echo "  Could not save the report." >&2; fi
  echo
fi
}

main "$@"
