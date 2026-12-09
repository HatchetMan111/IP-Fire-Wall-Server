#!/usr/bin/env bash
# Harness fuer install/ipfire.sh — ohne echten Proxmox-Host.
# Testet: bash -n, ShellCheck (falls vorhanden), DRY_RUN-Ausgabe,
# und den vollen Ablauf gegen Mock-Befehle (qm/pvesh/pvesm/ip/curl/id)
# inkl. Idempotenz beim zweiten Lauf.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/install/ipfire.sh"
FAIL=0

ok()   { printf '[PASS] %s\n' "$1"; }
bad()  { printf '[FAIL] %s\n' "$1"; FAIL=1; }
check() { # check <beschreibung> <kommando...>
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}

echo "== Syntax =="
check "bash -n install/ipfire.sh" bash -n "$SCRIPT"

if command -v shellcheck >/dev/null 2>&1; then
  echo "== ShellCheck =="
  check "shellcheck ohne Fehler" shellcheck -S warning "$SCRIPT"
else
  echo "[SKIP] shellcheck nicht installiert"
fi

echo "== DRY_RUN =="
DRY_OUT="$(mktemp)"
if DRY_RUN=1 bash "$SCRIPT" >"$DRY_OUT" 2>&1; then ok "DRY_RUN laeuft durch (Exit 0)"; else bad "DRY_RUN laeuft durch"; cat "$DRY_OUT"; fi
check "DRY_RUN erzeugt qm create" grep -q "qm create 120" "$DRY_OUT"
check "DRY_RUN naechste freie ID 120" grep -q "Naechste freie VM-ID: 120" "$DRY_OUT"
check "DRY_RUN net0 WAN-Bridge vmbr0" grep -q "virtio,bridge=vmbr0" "$DRY_OUT"
check "DRY_RUN net1 LAN-Bridge vmbr1" grep -q "virtio,bridge=vmbr1" "$DRY_OUT"
check "DRY_RUN ISO als CD-ROM" grep -q "media=cdrom" "$DRY_OUT"
check "DRY_RUN UEFI/q35 (Panic-Fix)" grep -q -- "--machine q35 --bios ovmf" "$DRY_OUT"
check "DRY_RUN EFI-Disk vorhanden" grep -q -- "--efidisk0" "$DRY_OUT"
check "DRY_RUN CD an SATA (sata2)" grep -q -- "--sata2" "$DRY_OUT"
check "DRY_RUN VirtIO-SCSI-Controller" grep -q "virtio-scsi-single" "$DRY_OUT"
check "DRY_RUN kein IDE-CD mehr" bash -c "! grep -q -- '--ide2' '$DRY_OUT'"
check "DRY_RUN onboot gesetzt" grep -q -- "--onboot 1" "$DRY_OUT"
check "DRY_RUN verweist auf Konsole/Web-UI 444" grep -q "https://<LAN-IP>:444" "$DRY_OUT"
rm -f "$DRY_OUT"

echo "== Mock-Lauf (simulierter Proxmox-Host) =="
WORK="$(mktemp -d)"
FAKEBIN="$WORK/bin"; STATE="$WORK/state"; ISO_DIR_A="$WORK/iso"
mkdir -p "$FAKEBIN" "$STATE" "$ISO_DIR_A"
export MOCK_STATE="$STATE" MOCK_BRIDGES="vmbr0 vmbr1"

cat > "$FAKEBIN/id" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "-u" ]; then echo 0; else /usr/bin/id "$@"; fi
MOCK

cat > "$FAKEBIN/qm" <<'MOCK'
#!/usr/bin/env bash
echo "qm $*" >> "$MOCK_STATE/calls.log"
cmd="${1:-}"; id="${2:-}"; cfg="$MOCK_STATE/vm.${id}.config"
case "$cmd" in
  status)
    [ -f "$MOCK_STATE/vm.${id}.exists" ] || exit 1
    if [ -f "$MOCK_STATE/vm.${id}.running" ]; then echo "status: running"; else echo "status: stopped"; fi
    ;;
  list)
    echo "      VMID NAME                 STATUS     MEM(MiB)     BOOTDISK(GB) PID"
    for f in "$MOCK_STATE"/vm.*.config; do
      [ -e "$f" ] || continue
      vid="$(basename "$f" | sed 's/vm\.\([0-9]*\)\.config/\1/')"
      vname="$(sed -n 's/^name: //p' "$f")"
      echo "      $vid $vname running 4096 16 0"
    done
    ;;
  create)
    shift 2
    name=""; net0=""; net1=""; onboot=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --name) name="$2"; shift 2;;
        --net0) net0="$2"; shift 2;;
        --net1) net1="$2"; shift 2;;
        --onboot) onboot="$2"; shift 2;;
        *) shift;;
      esac
    done
    : > "$MOCK_STATE/vm.${id}.exists"
    printf 'name: %s\nnet0: %s\nnet1: %s\nonboot: %s\n' "$name" "$net0" "$net1" "$onboot" > "$cfg"
    ;;
  set)
    shift 2
    while [ $# -gt 0 ]; do
      case "$1" in
        --onboot) sed -i "s/^onboot:.*/onboot: $2/" "$cfg"; grep -q '^onboot:' "$cfg" || echo "onboot: $2" >> "$cfg"; shift 2;;
        --net0) sed -i "s/^net0:.*/net0: $2/" "$cfg"; shift 2;;
        --net1) sed -i "s/^net1:.*/net1: $2/" "$cfg"; shift 2;;
        *) shift;;
      esac
    done
    ;;
  start) : > "$MOCK_STATE/vm.${id}.running";;
  config) cat "$cfg";;
  *) echo "mock qm: unbekannt: $*" >&2; exit 1;;
esac
MOCK

cat > "$FAKEBIN/pvesh" <<'MOCK'
#!/usr/bin/env bash
echo "pvesh $*" >> "$MOCK_STATE/calls.log"
if [ "${1:-} ${2:-}" = "get /cluster/nextid" ]; then echo 120; exit 0; fi
exit 1
MOCK

cat > "$FAKEBIN/pvesm" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "status" ]; then
  echo "Name        Type     Status     Total Used Available %"
  echo "local-lvm   lvmthin  active     1000  10   990       1.00%"
  echo "local       dir      active     1000  10   990       1.00%"
fi
MOCK

cat > "$FAKEBIN/ip" <<'MOCK'
#!/usr/bin/env bash
target="${@: -1}"
case "$*" in
  *"addr"*"dev"*)
    if [ "$target" = "vmbr0" ]; then echo "    inet 10.120.1.11/24 brd 10.120.1.255 scope global vmbr0"; fi
    exit 0
    ;;
esac
case " $MOCK_BRIDGES " in *" $target "*) echo "$target: <BROADCAST>"; exit 0;; esac
if [ -f "$MOCK_STATE/bridges" ] && grep -qx "$target" "$MOCK_STATE/bridges"; then
  echo "$target: <BROADCAST>"; exit 0
fi
exit 1
MOCK

cat > "$FAKEBIN/ifreload" <<'MOCK'
#!/usr/bin/env bash
echo "ifreload $*" >> "$MOCK_STATE/calls.log"
echo "vmbr1" >> "$MOCK_STATE/bridges"
MOCK
cp "$FAKEBIN/ifreload" "$FAKEBIN/ifup"

cat > "$FAKEBIN/curl" <<'MOCK'
#!/usr/bin/env bash
out=""; prev=""
for a in "$@"; do
  if [ "$prev" = "-o" ]; then out="$a"; fi
  prev="$a"
done
if [ -n "$out" ]; then
  truncate -s 200M "$out"
else
  echo '<a href="https://downloads.ipfire.org/releases/ipfire-2.x/2.29-core206/ipfire-2.29-core206-x86_64.iso">ISO</a>'
fi
MOCK

chmod +x "$FAKEBIN"/*

run_mock() {
  PATH="$FAKEBIN:$PATH" ISO_DIR="$ISO_DIR_A" bash "$SCRIPT"
}

MOCK1_OUT="$WORK/run1.out"
if run_mock >"$MOCK1_OUT" 2>&1; then ok "Mock-Lauf 1 erfolgreich (Erstellung)"; else bad "Mock-Lauf 1 erfolgreich"; cat "$MOCK1_OUT"; fi
check "qm create genau einmal" test "$(grep -c '^qm create' "$STATE/calls.log")" = "1"
check "qm start aufgerufen" grep -q '^qm start 120' "$STATE/calls.log"
check "ISO heruntergeladen (Mock)" test -s "$ISO_DIR_A/ipfire-2.29-core206-x86_64.iso"
check "Ausgabe nennt VMID 120" grep -q "VMID 120" "$MOCK1_OUT"
check "Verifikation im Mock ok" grep -q "Verifikation ok" "$MOCK1_OUT"

MOCK2_OUT="$WORK/run2.out"
if run_mock >"$MOCK2_OUT" 2>&1; then ok "Mock-Lauf 2 erfolgreich (idempotent)"; else bad "Mock-Lauf 2 erfolgreich"; cat "$MOCK2_OUT"; fi
check "zweiter Lauf: kein zweites qm create" test "$(grep -c '^qm create' "$STATE/calls.log")" = "1"
check "zweiter Lauf: vorhandene VM erkannt" grep -q "existiert bereits" "$MOCK2_OUT"

echo "== Szenario A: Single-NIC-Host (Auto-Fallback statt Abbruch) =="
make_sysfs() { # $1 = sysfs-Dir, $2 = 1 wenn freie enp2s0 existiert
  mkdir -p "$1/enp1s0/device" "$1/vmbr0/brif/enp1s0"
  : > "$1/enp1s0/master"
  if [ "$2" = "1" ]; then mkdir -p "$1/enp2s0/device"; fi
}
SA="$WORK/sa"; mkdir -p "$SA/state" "$SA/iso"
make_sysfs "$SA/sysfs" 0
printf 'auto vmbr0\niface vmbr0 inet static\n    bridge-ports enp1s0\n' > "$SA/interfaces"
SA_OUT="$WORK/sa.out"
if MOCK_STATE="$SA/state" MOCK_BRIDGES="vmbr0" SYS_CLASS_NET="$SA/sysfs" NET_INTERFACES_FILE="$SA/interfaces" \
     PATH="$FAKEBIN:$PATH" ISO_DIR="$SA/iso" bash "$SCRIPT" >"$SA_OUT" 2>&1; then
  ok "Single-NIC: Lauf erfolgreich (kein Abbruch)"
else
  bad "Single-NIC: Lauf erfolgreich (kein Abbruch)"; cat "$SA_OUT"
fi
check "Single-NIC: Fallback-Warnung ausgegeben" grep -q "Single-Bridge-Labor" "$SA_OUT"
check "Single-NIC: net1 auf vmbr0 verdrahtet" grep -q "^net1: virtio,bridge=vmbr0" "$SA/state/vm.120.config"
if grep -q "iface vmbr1" "$SA/interfaces"; then bad "Single-NIC: interfaces-Datei unberuehrt"; else ok "Single-NIC: interfaces-Datei unberuehrt"; fi

echo "== Szenario B: freie 2. NIC (Auto-Bridge) =="
SB="$WORK/sb"; mkdir -p "$SB/state" "$SB/iso"
make_sysfs "$SB/sysfs" 1
printf 'auto vmbr0\niface vmbr0 inet static\n    bridge-ports enp1s0\n' > "$SB/interfaces"
SB_OUT="$WORK/sb.out"
if MOCK_STATE="$SB/state" MOCK_BRIDGES="vmbr0" SYS_CLASS_NET="$SB/sysfs" NET_INTERFACES_FILE="$SB/interfaces" \
     PATH="$FAKEBIN:$PATH" ISO_DIR="$SB/iso" bash "$SCRIPT" >"$SB_OUT" 2>&1; then
  ok "2-NIC: Lauf erfolgreich"
else
  bad "2-NIC: Lauf erfolgreich"; cat "$SB_OUT"
fi
check "2-NIC: freie NIC erkannt" grep -q "Freie 2. Kabel-NIC erkannt: enp2s0" "$SB_OUT"
check "2-NIC: Bridge automatisch angelegt" grep -q "automatisch angelegt" "$SB_OUT"
check "2-NIC: Stanza in interfaces-Datei" grep -q "bridge-ports enp2s0" "$SB/interfaces"
check "2-NIC: Backup der interfaces-Datei" test -n "$(ls "$SB"/interfaces.bak.* 2>/dev/null)"
check "2-NIC: ifreload aufgerufen" grep -q '^ifreload' "$SB/state/calls.log"
check "2-NIC: net1 auf vmbr1 verdrahtet" grep -q "^net1: virtio,bridge=vmbr1" "$SB/state/vm.120.config"

echo "== Szenario C: Labor-VM auf echte Bridge umverdrahten =="
rm -f "$SA/state/vm.120.running"   # VM gestoppt simulieren
make_sysfs "$SA/sysfs" 1           # 2. NIC dazugekommen
SA2_OUT="$WORK/sa2.out"
if MOCK_STATE="$SA/state" MOCK_BRIDGES="vmbr0" SYS_CLASS_NET="$SA/sysfs" NET_INTERFACES_FILE="$SA/interfaces" \
     PATH="$FAKEBIN:$PATH" ISO_DIR="$SA/iso" bash "$SCRIPT" >"$SA2_OUT" 2>&1; then
  ok "Upgrade-Lauf erfolgreich"
else
  bad "Upgrade-Lauf erfolgreich"; cat "$SA2_OUT"
fi
check "Upgrade: Verdrahtung korrigiert" grep -q "Verdrahtung wird korrigiert" "$SA2_OUT"
check "Upgrade: net1 jetzt vmbr1" grep -q "^net1: virtio,bridge=vmbr1" "$SA/state/vm.120.config"
check "Upgrade: weiterhin nur ein qm create" test "$(grep -c '^qm create' "$SA/state/calls.log")" = "1"

echo "== Fehlfall: alles deaktiviert =="
FAIL_OUT="$WORK/fail.out"
mkdir -p "$WORK/sf/state"
if MOCK_STATE="$WORK/sf/state" MOCK_BRIDGES="vmbr0" AUTO_CREATE_LAN_BRIDGE=0 SINGLE_BRIDGE_FALLBACK=0 LAB_SINGLE_BRIDGE=0 \
     SYS_CLASS_NET="$SA/sysfs" NET_INTERFACES_FILE="$SA/interfaces" \
     PATH="$FAKEBIN:$PATH" ISO_DIR="$WORK/iso2" bash "$SCRIPT" >"$FAIL_OUT" 2>&1; then
  bad "ohne Auto-Features wird abgebrochen"
else
  ok "ohne Auto-Features wird abgebrochen"
fi
check "Fehlfall erklaert Optionen" grep -q "keine freie 2. Karte gefunden" "$FAIL_OUT"

rm -rf "$WORK"
echo
if [ "$FAIL" = "0" ]; then echo "HARNESS: ALLE TESTS GRUEN"; else echo "HARNESS: FEHLER (s. o.)"; exit 1; fi
