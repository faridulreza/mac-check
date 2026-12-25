#!/bin/bash
# Feeds made-up readings into mac-check and verifies that tampering is reported. Runs on any Mac.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# A healthy, untampered baseline. Each case overrides part of it.
BASE='MODEL=Mac14,15; NAME="MacBook Air"; NRED=0; NWARN=0; REDS=; WARNS=; MFG=$((NOW-1000*86400)); BMFG=$((MFG-20*86400)); ACT=$((NOW-900*86400)); HASB=1; CYC=200; DES=5760; NOM=5300; RAW=5200; HEALTH=92; UIH=92; BCOND=Good; VOLT=12600; S_USED=3; S_W=20000; S_R=40000; S_H=1500; S_PC=500; S_US=5; S_ERR=0; S_CW=0; S_SP=100; ALOCK=activation_lock_disabled;'
t() { # name, overrides, expected text, [text that must be absent]
  awk -v ins="$BASE $2" '/^# ---------- age ----------/{print ins} {print}' mac-check.sh > "$T/$1.sh"
  bash "$T/$1.sh" --redact > "$T/$1.out" 2>"$T/$1.err"
  if tr -s ' \n' ' ' < "$T/$1.out" | grep -qF -- "$3" && [ ! -s "$T/$1.err" ] && { [ -z "$4" ] || ! grep -qF -- "$4" "$T/$1.out"; }
  then echo "pass  $1"; else echo "FAIL  $1"; cat "$T/$1.err"; touch "$T/failed"; fi
}
t healthy        ''                                   'No sign of battery tampering' 'RED FLAGS' &
t cycles-reset   'CYC=12; HEALTH=82; UIH=82'          'cycle count was probably reset' &
t capacity-reset 'CYC=377; HEALTH=100; UIH=100'       'capacity was probably reset' 'LOOKS GOOD' &
t replaced-pack  'BMFG=$((MFG+400*86400))'            'months after the Mac: replaced' &
t new-pack-old-ssd 'CYC=5; HEALTH=100; UIH=100; S_H=3000' 'yet SSD shows heavy use' &
t faked-health   'HEALTH=78; UIH=98'                  'disagree by 20 points' &
wait
t wrong-pack     'DES=4000'                           'wrong or fake pack' &
t failing-ssd    'S_ERR=4; S_USED=85'                 'media errors' &
t impossible-hours 'S_H=90000'                        "exceed the machine's age" &
t no-ssd-data    'S_W=; S_USED='                      'cannot be cross-checked' &
t desktop        'HASB=0; HEALTH='                    'none found (desktop Mac?)' 'Battery health' &
t locked         'ALOCK=activation_lock_enabled'      'Activation Lock is ON' &
wait
t usage-typical  ''                                   'typical for its age' 'earlier owners' &
t usage-light    'S_H=150; S_W=2000; S_PC=100'        'light for its age' &
t usage-heavy    'S_H=9000; S_W=200000; S_PC=5000'    'heavy for its age' &
t used-before    'ACT=$((NOW-120*86400)); S_H=4000; S_W=60000; S_PC=1500' 'Ask about earlier owners' &
t just-erased    'ACT=$((NOW-86400))'                 'typical for its age' 'earlier owners' &
t no-age-known   'MFG=; ACT='                         'at a typical pace' 'for its age' &
wait
[ ! -e "$T/failed" ]
