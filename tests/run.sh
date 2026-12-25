#!/bin/bash
# Feeds made-up readings into mac-check and verifies that tampering is reported. Runs on any Mac.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# A healthy, untampered baseline. Each case overrides part of it.
BASE='MODEL=Mac14,15; NAME="MacBook Air"; NRED=0; NWARN=0; REDS=; WARNS=; MFG=$((NOW-1000*86400)); BMFG=$((MFG-20*86400)); ACT=$((NOW-900*86400)); HASB=1; CYC=200; DES=5760; NOM=5300; RAW=5200; HEALTH=92; UIH=92; BCOND=Good; VOLT=12600; S_USED=3; S_W=20000; S_R=40000; S_H=1500; S_PC=500; S_US=5; S_ERR=0; S_CW=0; S_SP=100; ALOCK=activation_lock_disabled; G_CHIP=bq40z651; G_HRS=24400; G_SMP=390400; G_LQ=195; ABM=no; ABMD=$NOW; PANICS=0; K_SCR="✓Original: matches the factory record"; K_SYS="✓Not modified"; LAPTOP=1; DEV_SPK=yes; DEV_MIC=yes; DEV_CAM=yes; DEV_WIFI=yes; DEV_BT=yes; DEV_TID=yes; DEV_PAD=yes; DEV_TB=2; DSM=Verified; HRAW=92;'
t() { # name, overrides, expected text, [text that must be absent]
  awk -v ins="$BASE $2" '/^# ---------- age ----------/{print ins} {print}' mac-check.sh > "$T/$1.sh"
  bash "$T/$1.sh" --redact > "$T/$1.out" 2>"$T/$1.err"
  if tr -s ' \n' ' ' < "$T/$1.out" | grep -qF -- "$3" && [ ! -s "$T/$1.err" ] && { [ -z "$4" ] || ! grep -qF -- "$4" "$T/$1.out"; }
  then echo "pass  $1"; else echo "FAIL  $1"; cat "$T/$1.err"; touch "$T/failed"; fi
}
t healthy        ''                                   'No sign of battery tampering' 'RED FLAGS' &
t cycles-reset   'CYC=12; G_LQ=10; HEALTH=82; UIH=82'          'cycle count was probably reset' &
t capacity-reset 'CYC=377; HEALTH=100; UIH=100'       'capacity was probably reset' 'LOOKS GOOD' &
t replaced-pack  'BMFG=$((MFG+400*86400))'            'months after the Mac: replaced' &
t new-pack-old-ssd 'CYC=5; G_LQ=4; HEALTH=100; UIH=100; S_H=3000' 'yet SSD shows heavy use' &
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
t no-age-known   'MFG=; ACT=; MODEL=Mac99,1'                         'at a typical pace' 'for its age' &
wait
t clock-original ''                                   "matches the Mac's age" 'battery replaced' &
t clock-young    'BMFG=; G_HRS=4800; G_SMP=76800'     'battery replaced or its chip reset' "matches the Mac's age" &
t clock-old-pack 'BMFG=; G_HRS=40000; G_SMP=640000'   'possibly a transplanted pack' &
t clock-rewritten 'G_HRS=2000'                        'Two clocks inside the battery chip disagree' "matches the Mac's age" &
t clock-other-chip 'G_CHIP=other; G_HRS=2000'         'consistent with original battery' 'RED FLAGS' &
t clock-missing  'BMFG=; G_HRS=; G_SMP=; G_LQ='       'originality not confirmed' 'RED FLAGS' &
wait
t count-rollback 'G_LQ=650'                           'cycle count was rolled back' &
t company-owned  'ABM=yes'                            'a company or school owns this Mac' &
t company-unknown 'ABM='                              'No sign of battery tampering' 'company record' &
t panics-many    'PANICS=5; PLAST=$NOW'               '5 kernel panic logs' &
t panics-one     'PANICS=1; PLAST=$NOW'               'usually software' 'ASK THE SELLER' &
t panics-unreadable 'PANICS='                         'Crash logs not readable' 'No kernel panics' &
wait
t age-from-model 'MFG=; ACT='                         'build date not readable' 'replaced' &
t clock-one-counter 'BMFG=; G_SMP='                   "matches the Mac's age" 'originality not confirmed' &
t clock-odd-unit 'BMFG=; G_SMP=; G_HRS=99'            'plausible for the use the SSD shows' 'ASK THE SELLER' &
t no-clock-low-cycles 'BMFG=; G_HRS=; G_SMP=; G_LQ=; CYC=8' 'low for the use the SSD shows' &
t no-raw-capacity 'HRAW=; HEALTH=92'                  'not provided by this battery chip' 'RED FLAGS' &
t ssd-failing-basic 'S_W=; S_USED=; S_H=; DSM=Failing' 'reports the SSD is failing' &
wait
t device-missing 'DEV_CAM='                           'Not detected: Camera' &
t desktop-devices 'LAPTOP=0; DEV_CAM=; DEV_TID=; DEV_PAD=; DEV_MIC=; HASB=0; HEALTH=' 'All expected built-in devices' 'Not detected' &
wait
t key-original   ''                                   'Battery ✓ Looks original: its clock' &
t key-tampered   'NOM=5760; HEALTH=100; HRAW=100; UIH=100; CYC=377' 'Battery ✗ SUSPICIOUS' 'Looks original' &
t key-replaced   'BMFG=$((MFG+400*86400))'            'Battery ! Replaced: made about 13 months' 'Looks original' &
t key-low-cycles 'CYC=20; G_LQ=10; S_H=3000'          'Battery ! Questionable' 'Looks original' &
t key-locked     'ABM=yes'                            'Locks ✗ LOCKED OR COMPANY-OWNED' &
t key-unknown    'BMFG=; G_HRS=; G_SMP=; G_LQ=; ALOCK=' 'Battery ? Could not confirm' &
t flags-first    'S_ERR=4'                            'Do not pay until explained. RED FLAGS ✗ SSD has 4 media errors' &
wait
[ ! -e "$T/failed" ]
