#!/usr/bin/env bash
# IPFire — Proxmox VE Community-Scripts-konformer VM-Installer
#
# Erstellt eine bootfertige IPFire-VM (2 NICs: WAN/LAN) auf einem
# Proxmox-Host. IPFire ist ein eigenes Firewall-OS und kein LXC-Programm,
# daher wird eine VM angelegt (kein Container, kein eigenes Frontend:
# die IPFire-Web-UI auf Port 444 bringt das System selbst mit).
#
# Ablauf: neueste x86_64-ISO von ipfire.org laden, VM mit local-lvm
# (Thin-Pool) erstellen, starten. Anschliessend den IPFire-Setup-Wizard
# (Passwoerter, Zonen, LAN-IP) einmalig in der Proxmox-Konsole durchklicken.
#
# Einzeiler (auf dem Proxmox-Host, als root):
#   bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/IP-Fire-Wall-Server/main/install/ipfire.sh)"
#
# Vorschau ohne Aenderungen am Host:
#   DRY_RUN=1 bash install/ipfire.sh
set -euo pipefail

# ------------------- Konfiguration (Env ueberschreibbar) -------------------
APP_NAME="ipfire"
VMID="${VMID:-}"                            # leer = vorhandene 'ipfire'-VM finden, sonst naechste freie ID
VM_HOSTNAME="${VM_HOSTNAME:-ipfire}"
CORES="${CORES:-2}"
MEMORY="${MEMORY:-4096}"
DISK="${DISK:-16}"                          # GB auf dem Thin-Pool
STORAGE="${STORAGE:-local-lvm}"             # Thin-Pool, nie die Host-Root-Platte
WAN_BRIDGE="${WAN_BRIDGE:-vmbr0}"           # Bridge an der Modem-/WAN-NIC
LAN_BRIDGE="${LAN_BRIDGE:-vmbr1}"           # Bridge an der LAN-NIC (2. physische NIC oder VLAN-Trunk)
LAB_SINGLE_BRIDGE="${LAB_SINGLE_BRIDGE:-0}" # 1 = WAN+LAN testweise auf dieselbe Bridge (NUR Labor!)
AUTO_CREATE_LAN_BRIDGE="${AUTO_CREATE_LAN_BRIDGE:-1}"   # 1 = freie 2. Kabel-NIC erkennen und LAN-Bridge selbst anlegen
SINGLE_BRIDGE_FALLBACK="${SINGLE_BRIDGE_FALLBACK:-1}"   # 1 = ohne 2. NIC als Single-Bridge-Labor starten statt abbrechen
NET_INTERFACES_FILE="${NET_INTERFACES_FILE:-/etc/network/interfaces}"
SYS_CLASS_NET="${SYS_CLASS_NET:-/sys/class/net}"
ISO_DIR="${ISO_DIR:-/var/lib/vz/template/iso}"
ISO_URL="${ISO_URL:-}"                      # leer = neueste x86_64-ISO von ipfire.org ermitteln
IPFIRE_DOWNLOAD_PAGE="${IPFIRE_DOWNLOAD_PAGE:-https://www.ipfire.org/download}"
DRY_RUN="${DRY_RUN:-0}"

# ------------------- Logging ----------------------------------------------
RED=$'\033[1;31m'; GRN=$'\033[1;32m'; YEL=$'\033[1;33m'; NC=$'\033[0m'
LOG="/tmp/${APP_NAME}-install.log"
: > "$LOG" 2>/dev/null || LOG="/tmp/${APP_NAME}-install$$.log"
msg()  { printf '%s==>%s %s\n' "$GRN" "$NC" "$*" | tee -a "$LOG"; }
warn() { printf '%s[!]%s %s\n' "$YEL" "$NC" "$*" | tee -a "$LOG"; }
err()  { printf '%s[x]%s %s\n' "$RED" "$NC" "$*" | tee -a "$LOG" >&2; }

# Zeichnet eine huebsche Box um die uebergebenen Zeilen (Inhalt ASCII halten).
box() {
  local width=64 line inner pad
  printf '%s\n' "╭$(printf '─%.0s' $(seq 1 $width))╮"
  for line in "$@"; do
    inner=" $line"
    pad=$(( width - ${#inner} ))
    [ "$pad" -lt 0 ] && pad=0
    printf '│%-*s│\n' "$width" "$inner"
  done
  printf '%s\n' "╰$(printf '─%.0s' $(seq 1 $width))╯"
}

on_error() {
  local code=$? line=$1
  printf '\n%s==== INSTALLATION FEHLGESCHLAGEN ====%s\n' "$RED" "$NC"
  printf 'Exit-Code: %s   Zeile: %s\n' "$code" "$line"
  printf 'Letzte 40 Zeilen des Install-Logs (%s):\n' "$LOG"
  tail -n 40 "$LOG" 2>/dev/null || true
  printf '\nTipp: vollstaendigen Stacktrace mit "bash -x install/%s.sh" erhalten.\n' "$APP_NAME"
  exit "$code"
}
trap 'on_error $LINENO' ERR

# Fuehrt einen veraendernden Befehl aus (oder zeigt ihn nur im Dry-Run).
run_cmd() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] %s\n' "$*" | tee -a "$LOG"
  else
    "$@" 2>&1 | tee -a "$LOG"
  fi
}

# ------------------- Grundpruefungen ---------------------------------------
if [ "$DRY_RUN" = "1" ]; then
  warn "DRY_RUN aktiv: es wird nichts am Host veraendert."
else
  [ "$(id -u)" -eq 0 ] || { err "Bitte als root ausfuehren."; exit 1; }
  command -v qm >/dev/null || { err "Kein Proxmox-Host (qm fehlt)."; exit 1; }
  command -v pvesh >/dev/null || { err "Kein Proxmox-Host (pvesh fehlt)."; exit 1; }
  command -v curl >/dev/null || { err "curl fehlt (apt install -y curl)."; exit 1; }
fi

# Storage muss existieren — Standard ist der Thin-Pool local-lvm.
if [ "$DRY_RUN" != "1" ]; then
  pvesm status 2>/dev/null | awk '{print $1}' | grep -qx "$STORAGE" \
    || { err "Storage '$STORAGE' nicht gefunden. Vorhanden: $(pvesm status 2>/dev/null | awk 'NR>1{print $1}' | paste -sd, -)."; exit 1; }
fi

# Bridges pruefen: Ohne getrennte WAN-/LAN-Bridge keine Firewall-VM.
# Dem User wird moeglichst alles abgenommen: fehlt die LAN-Bridge, erkennt
# das Script eine freie 2. Kabel-NIC und legt die Bridge selbst an
# (persistent in der interfaces-Datei, mit Backup). Gibt es keine 2. NIC
# (z. B. Single-NIC-Host), faellt es auf ein Single-Bridge-Labor zurueck,
# statt abzubrechen — sobald eine 2. NIC da ist (auch USB-NIC), stellt ein
# erneuter Lauf die Verdrahtung automatisch richtig.
bridge_ok() { [ "$DRY_RUN" = "1" ] || ip link show "$1" >/dev/null 2>&1; }

find_free_wired_nic() {
  [ -d "$SYS_CLASS_NET" ] || return 1
  local d name
  for d in "$SYS_CLASS_NET"/enp* "$SYS_CLASS_NET"/ens* "$SYS_CLASS_NET"/eno* "$SYS_CLASS_NET"/eth*; do
    [ -e "$d" ] || continue
    name="$(basename "$d")"
    [ -e "$d/device" ] || continue                    # physische Hardware, kein veth/tap/bridge
    [ ! -e "$d/master" ] || continue                  # nicht schon in einer Bridge
    [ ! -e "$SYS_CLASS_NET/$WAN_BRIDGE/brif/$name" ] || continue
    if [ "$DRY_RUN" != "1" ] && ip -4 addr show dev "$name" 2>/dev/null | grep -q "inet "; then
      continue                                        # traegt schon eine IP (Management o. ae.) — Finger weg
    fi
    printf '%s\n' "$name"
    return 0
  done
  return 1
}

create_lan_bridge() { # $1 = freie NIC, $LAN_BRIDGE wird persistent angelegt + live aktiviert
  local nic="$1" bak
  bak="${NET_INTERFACES_FILE}.bak.$(date +%Y%m%d%H%M%S)"
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] cp -a %s %s\n[dry-run] Bridge-Stanza fuer %s mit Port %s an %s anhaengen\n' \
      "$NET_INTERFACES_FILE" "$bak" "$LAN_BRIDGE" "$nic" "$NET_INTERFACES_FILE" | tee -a "$LOG"
    return 0
  fi
  cp -a "$NET_INTERFACES_FILE" "$bak"
  msg "Backup der interfaces-Datei: $bak"
  if ! grep -q "^iface $LAN_BRIDGE " "$NET_INTERFACES_FILE"; then
    cat >> "$NET_INTERFACES_FILE" <<EOF

auto $LAN_BRIDGE
iface $LAN_BRIDGE inet manual
    bridge-ports $nic
    bridge-stp off
    bridge-fd 0
EOF
    msg "Bridge-Stanza fuer $LAN_BRIDGE (Port $nic) in $NET_INTERFACES_FILE eingetragen."
  fi
  if command -v ifreload >/dev/null 2>&1; then
    run_cmd ifreload -a
  else
    run_cmd ifup "$LAN_BRIDGE"
  fi
  local _try
  for _try in $(seq 1 10); do
    bridge_ok "$LAN_BRIDGE" && return 0
    sleep 1
  done
  err "Bridge $LAN_BRIDGE nach Aktivierung nicht sichtbar (Backup: $bak)."
  return 1
}

if ! bridge_ok "$WAN_BRIDGE"; then
  err "WAN-Bridge '$WAN_BRIDGE' existiert nicht (ip link show $WAN_BRIDGE)."
  err "Anleitung: 2. physische NIC anlegen oder VLAN-Trunk nutzen, s. README."
  exit 1
fi

LAN_BRIDGE_MODE="existing"
if ! bridge_ok "$LAN_BRIDGE"; then
  FREE_NIC=""
  if [ "$AUTO_CREATE_LAN_BRIDGE" = "1" ]; then
    FREE_NIC="$(find_free_wired_nic || true)"
  fi
  if [ -n "$FREE_NIC" ]; then
    msg "Freie 2. Kabel-NIC erkannt: $FREE_NIC — lege LAN-Bridge '$LAN_BRIDGE' automatisch an ..."
    if create_lan_bridge "$FREE_NIC"; then
      LAN_BRIDGE_MODE="auto-created"
      msg "LAN-Bridge '$LAN_BRIDGE' automatisch angelegt (Port $FREE_NIC)."
    else
      warn "Automatische Bridge-Anlage fehlgeschlagen — versuche Fallback unten."
    fi
  fi
fi

if ! bridge_ok "$LAN_BRIDGE"; then
  if [ "$LAB_SINGLE_BRIDGE" = "1" ] || [ "$SINGLE_BRIDGE_FALLBACK" = "1" ]; then
    warn "Keine getrennte LAN-Bridge und keine freie 2. Kabel-NIC gefunden."
    warn "Single-Bridge-Labor: WAN+LAN beide auf '$WAN_BRIDGE' (NICHT produktiv)."
    warn "Fuer den Produktivbetrieb: 2. NIC/USB-NIC einstecken, dann diesen Einzeiler erneut laufen lassen — Bridge und Verdrahtung werden automatisch korrigiert."
    LAN_BRIDGE="$WAN_BRIDGE"
    LAN_BRIDGE_MODE="single-bridge-fallback"
  else
    err "LAN-Bridge '$LAN_BRIDGE' existiert nicht und keine freie 2. Karte gefunden."
    err "Optionen: LAN_BRIDGE=<bestehende Bridge> setzen, AUTO_CREATE_LAN_BRIDGE=1 (Default) mit freier 2. NIC,"
    err "SINGLE_BRIDGE_FALLBACK=1 fuer ein Single-Bridge-Labor, oder LAB_SINGLE_BRIDGE=1. Details im README, Abschnitt 'Netzwerk'."
    exit 1
  fi
fi

# ------------------- VM-ID bestimmen (idempotent) --------------------------
find_vm_by_name() {
  [ "$DRY_RUN" = "1" ] && return 1
  qm list 2>/dev/null | awk -v n="$VM_HOSTNAME" '$2 == n {print $1; exit}'
}

VM_EXISTS=0
EXISTING_ID="$(find_vm_by_name || true)"
if [ -n "$EXISTING_ID" ]; then
  VMID="$EXISTING_ID"
  VM_EXISTS=1
elif [ -n "$VMID" ]; then
  if [ "$DRY_RUN" != "1" ] && qm status "$VMID" >/dev/null 2>&1; then
    err "VMID $VMID ist bereits belegt (Name: $(qm config "$VMID" 2>/dev/null | sed -n 's/^name: //p'))."
    err "Bitte VMID leer lassen (naechste freie ID) oder eine freie ID waehlen."
    exit 1
  fi
else
  if [ "$DRY_RUN" = "1" ]; then VMID=120; else VMID="$(pvesh get /cluster/nextid)"; fi
  msg "Naechste freie VM-ID: $VMID"
fi

# ------------------- IPFire-ISO beschaffen ---------------------------------
resolve_iso_url() {
  if [ -n "$ISO_URL" ]; then printf '%s\n' "$ISO_URL"; return 0; fi
  if [ "$DRY_RUN" = "1" ]; then
    printf '%s\n' "https://downloads.ipfire.org/releases/ipfire-2.x/<VERSION>/ipfire-<VERSION>-x86_64.iso"; return 0
  fi
  local url
  url="$(curl -fsSL --max-time 60 "$IPFIRE_DOWNLOAD_PAGE" 2>>"$LOG" \
        | grep -oE 'https://downloads\.ipfire\.org/[^" ]+-x86_64\.iso' | head -n 1 || true)"
  [ -n "$url" ] || { err "Konnte aktuelle IPFire-x86_64-ISO auf $IPFIRE_DOWNLOAD_PAGE nicht finden."; return 1; }
  printf '%s\n' "$url"
}

ISO_URL_RESOLVED="$(resolve_iso_url)"
ISO_NAME="$(basename "$ISO_URL_RESOLVED")"
ISO_PATH="${ISO_DIR}/${ISO_NAME}"
msg "IPFire-ISO: $ISO_URL_RESOLVED"

if [ "$DRY_RUN" = "1" ]; then
  printf '[dry-run] wuerde ISO nach %s laden (falls nicht vorhanden)\n' "$ISO_PATH" | tee -a "$LOG"
elif [ -s "$ISO_PATH" ]; then
  msg "ISO bereits vorhanden: $ISO_PATH — weiterverwenden."
else
  mkdir -p "$ISO_DIR"
  msg "Lade IPFire-ISO herunter (einmalig, einige 100 MB) …"
  curl -fL --progress-bar --max-time 1800 -o "${ISO_PATH}.tmp" "$ISO_URL_RESOLVED" 2>>"$LOG"
  mv "${ISO_PATH}.tmp" "$ISO_PATH"
fi

# ------------------- VM erstellen / aktualisieren --------------------------
EXPECT_WAN_BRIDGE="$WAN_BRIDGE"
EXPECT_LAN_BRIDGE="$LAN_BRIDGE"
if [ "$VM_EXISTS" = "1" ]; then
  warn "VM $VMID ($VM_HOSTNAME) existiert bereits — keine Neuerstellung."
  run_cmd qm set "$VMID" --onboot 1
  # Verdrahtung an den Ist-Zustand angleichen (z. B. nach nachgeruesteter 2. NIC):
  if [ "$DRY_RUN" != "1" ]; then
    CUR_NET0="$(qm config "$VMID" 2>/dev/null | sed -n 's/^net0:.*bridge=\([^, ]*\).*/\1/p')"
    CUR_NET1="$(qm config "$VMID" 2>/dev/null | sed -n 's/^net1:.*bridge=\([^, ]*\).*/\1/p')"
    if [ "$CUR_NET0" != "$WAN_BRIDGE" ] || [ "$CUR_NET1" != "$LAN_BRIDGE" ]; then
      if qm status "$VMID" 2>/dev/null | grep -q "status: running"; then
        warn "VM laeuft noch mit alter Verdrahtung (net0=$CUR_NET0 net1=$CUR_NET1, Ziel: $WAN_BRIDGE/$LAN_BRIDGE)."
        warn "Nach 'qm stop $VMID' und erneutem Einzeiler-Lauf wird sie automatisch umverdrahtet."
        EXPECT_WAN_BRIDGE="${CUR_NET0:-$WAN_BRIDGE}"
        EXPECT_LAN_BRIDGE="${CUR_NET1:-$LAN_BRIDGE}"
      else
        msg "Verdrahtung wird korrigiert: net0=$WAN_BRIDGE net1=$LAN_BRIDGE ..."
        run_cmd qm set "$VMID" --net0 "virtio,bridge=${WAN_BRIDGE}" --net1 "virtio,bridge=${LAN_BRIDGE}"
      fi
    fi
  fi
else
  msg "Erstelle VM $VMID ($VM_HOSTNAME): ${CORES} vCPU, ${MEMORY} MB RAM, ${DISK} GB auf $STORAGE …"
  # Bootweg UEFI/q35 + VirtIO-SCSI + SATA-CD ist Pflicht: Mit SeaBIOS +
  # IDE-CD (bzw. Default-MegaRAID-SCSI) stoppt der IPFire-Installer-Kernel
  # (6.18-ipfire) mit "VFS: Unable to mount root fs on unknown-block(0,0)",
  # weil Syslinux das zstd-komprimierte instroot-Initrd nicht sauber
  # entpackt. Per OVMF/GRUB bootet er fehlerfrei bis zur Sprachauswahl
  # (live an VM 114 auf Proxmox VE 10.1/QEMU 10.1 verifiziert).
  run_cmd qm create "$VMID" \
    --name "$VM_HOSTNAME" \
    --ostype l26 \
    --machine q35 --bios ovmf \
    --efidisk0 "${STORAGE}:1" \
    --cores "$CORES" --sockets 1 --memory "$MEMORY" \
    --scsihw virtio-scsi-single \
    --scsi0 "${STORAGE}:${DISK},iothread=1" \
    --sata2 "${ISO_PATH},media=cdrom" \
    --net0 "virtio,bridge=${WAN_BRIDGE}" \
    --net1 "virtio,bridge=${LAN_BRIDGE}" \
    --boot "order=sata2;scsi0" \
    --onboot 1 \
    --agent enabled=1 \
    --description "IPFire Firewall (WAN=${WAN_BRIDGE}, LAN=${LAN_BRIDGE}) - Setup-Wizard in der Proxmox-Konsole durchklicken, danach Web-UI https://<LAN-IP>:444"
fi

# ------------------- Start ---------------------------------------------------
if [ "$DRY_RUN" = "1" ]; then
  printf '[dry-run] wuerde VM %s starten (qm start)\n' "$VMID" | tee -a "$LOG"
elif qm status "$VMID" 2>/dev/null | grep -q "status: running"; then
  msg "VM $VMID laeuft bereits."
else
  msg "Starte VM $VMID …"
  run_cmd qm start "$VMID"
fi

# ------------------- Verifikation -------------------------------------------
if [ "$DRY_RUN" = "1" ]; then
  msg "Dry-Run-Verifikation uebersprungen (keine Host-Aenderungen)."
else
  qm status "$VMID" 2>/dev/null | grep -q "status: running" \
    || { err "Verifikation fehlgeschlagen: VM $VMID laeuft nicht."; exit 1; }
  qm config "$VMID" 2>/dev/null | grep -q "^net0:.*bridge=${EXPECT_WAN_BRIDGE}" \
    || { err "Verifikation fehlgeschlagen: net0 (WAN=${EXPECT_WAN_BRIDGE}) fehlt in der VM-Konfig."; qm config "$VMID"; exit 1; }
  qm config "$VMID" 2>/dev/null | grep -q "^net1:.*bridge=${EXPECT_LAN_BRIDGE}" \
    || { err "Verifikation fehlgeschlagen: net1 (LAN=${EXPECT_LAN_BRIDGE}) fehlt in der VM-Konfig."; qm config "$VMID"; exit 1; }
  qm config "$VMID" 2>/dev/null | grep -q "^onboot: 1" \
    || { err "Verifikation fehlgeschlagen: onboot ist nicht aktiv."; exit 1; }
  [ -s "$ISO_PATH" ] || { err "Verifikation fehlgeschlagen: ISO $ISO_PATH fehlt."; exit 1; }
  msg "Verifikation ok: VM laeuft, WAN/LAN korrekt verdrahtet, onboot aktiv."
fi

# ------------------- Abschluss ------------------------------------------------
# Vorschlags-LAN-IP: darf nicht im Management-/WAN-Subnetz des Hosts liegen.
SUGGESTED_LAN_IP="192.168.10.1"
if [ "$DRY_RUN" != "1" ]; then
  HOST_SUBNET="$(ip -4 addr show dev "$WAN_BRIDGE" 2>/dev/null | sed -n 's/.*inet \([0-9]*\.[0-9]*\.[0-9]*\)\..*/\1/p' | head -n 1)"
  [ "$HOST_SUBNET" = "192.168.10" ] && SUGGESTED_LAN_IP="192.168.11.1"
  [ "$HOST_SUBNET" = "192.168.11" ] && SUGGESTED_LAN_IP="192.168.10.1"
fi

LAN_MODE_LINE="LAN-Bridge: $LAN_BRIDGE ($LAN_BRIDGE_MODE)"
case "$LAN_BRIDGE_MODE" in
  auto-created)          LAN_MODE_LINE="$LAN_MODE_LINE - automatisch angelegt" ;;
  single-bridge-fallback) LAN_MODE_LINE="$LAN_MODE_LINE - LABOR, nicht produktiv!" ;;
esac

box \
  "IPFire-VM bereit: VMID $VMID ($VM_HOSTNAME)" \
  "WAN-Bridge: $WAN_BRIDGE  |  $LAN_MODE_LINE" \
  "" \
  "Naechster Schritt (einmalig, ~5 Min.):" \
  "  1) Proxmox-UI -> VM $VMID -> Konsole oeffnen" \
  "  2) IPFire-Setup-Wizard durchklicken:" \
  "     Passwoerter, Zeitzone, RED=WAN (net0), GREEN=LAN (net1)" \
  "  3) LAN-IP im Wizard vergeben, z. B. $SUGGESTED_LAN_IP/24" \
  "" \
  "Danach Web-UI:  https://<LAN-IP>:444  (admin)" \
  "Reboot-sicher: onboot=1 ist gesetzt."

msg "Fertig. Log: $LOG"
