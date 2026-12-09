# IPFire auf Proxmox (VM-Installer)

Erstellt per Einzeiler eine bootfertige [IPFire](https://www.ipfire.org/)-Firewall-VM auf einem Proxmox VE Host – im Stil der Proxmox VE Community Scripts.

> **Hinweis:** Inoffizielles Community-Script. Keine Verbindung zum IPFire-Projekt oder zu Proxmox. Details zu Lizenz und Markenrechten im Abschnitt [„Lizenz & Rechtliches“](#lizenz--rechtliches) unten.

**Warum VM statt LXC?** IPFire ist ein eigenes Firewall-Betriebssystem (kein Debian-Paket) und lässt sich nicht in einen LXC-Container installieren. Deshalb legt das Script eine VM mit zwei Netzwerkkarten an (WAN + LAN). Die Web-UI (Port 444) bringt IPFire selbst mit – es gibt kein separates App-Frontend und keinen Cloud-Zwang; nach dem ISO-Download läuft alles lokal.

## Einzeiler

Auf dem **Proxmox-Host als root** ausführen:

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/IP-Fire-Wall-Server/main/install/ipfire.sh)"
```

Erst nur schauen, was passieren würde (ändert nichts am Host):

```bash
DRY_RUN=1 bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/IP-Fire-Wall-Server/main/install/ipfire.sh)"
```

## Voraussetzungen

- Proxmox VE Host, Ausführung als `root`
- Eine WAN-Bridge (z. B. `vmbr0` an der Modem-/Management-NIC) muss existieren. Alles Weitere rund um die LAN-Bridge übernimmt das Script selbst (s. nächster Abschnitt) – **keine Handarbeit in der Proxmox-UI nötig**.
- Storage `local-lvm` (Thin-Pool) vorhanden – nie die Host-Root-Platte
- Internetzugang des Hosts für den einmaligen ISO-Download von ipfire.org

### Netzwerk: so viel wie möglich wird abgenommen

Fehlt die LAN-Bridge (Default `vmbr1`), arbeitet das Script automatisch in dieser Reihenfolge:

1. **Freie 2. Kabel-NIC erkennen & Bridge selbst anlegen:** Das Script sucht eine physische Kabel-NIC, die in keiner Bridge hängt und keine IP trägt, legt dafür `vmbr1` persistent in `/etc/network/interfaces` an (vorher Backup als `interfaces.bak.<Zeitstempel>`, Management-Bridge wird nicht angefasst), aktiviert sie live (`ifreload -a`) und verifiziert sie. Das gilt auch für eine eingesteckte USB-Ethernet-NIC.
2. **Single-Bridge-Labor als Fallback:** Gibt es keine 2. NIC (Single-NIC-Host), bricht das Script **nicht** ab, sondern startet die Test-VM mit beiden NICs auf `vmbr0` – deutlich als Labor markiert, **nicht produktiv**. Sobald eine 2. NIC eingesteckt ist, stellt ein erneuter Einzeiler-Lauf Bridge *und* VM-Verdrahtung automatisch richtig (VM wird dafür gestoppt umverdrahtet; läuft sie noch, gibt es eine klare Anweisung `qm stop` + Re-Run).
3. Nur mit `AUTO_CREATE_LAN_BRIDGE=0` **und** `SINGLE_BRIDGE_FALLBACK=0` bricht das Script bei fehlender LAN-Bridge ab (strenger Modus).

Für den Produktivbetrieb bleibt die Empfehlung: zweite NIC (oder USB-NIC) am Host, dann Einzeiler einfach erneut ausführen – den Rest erledigt das Script. Das Proxmox-Management bleibt immer auf der WAN-/Management-Bridge, niemals im IPFire-WAN.

## Was das Script tut

1. Prüft root, `qm`/`pvesh`/`curl`, Storage `local-lvm` und die WAN-Bridge; fehlt die LAN-Bridge, legt er sie bei freier 2. Kabel-NIC selbst an (s. „Netzwerk“ oben) oder fällt auf das Single-Bridge-Labor zurück
2. Ermittelt die **nächste freie VM-ID** (oder findet eine vorhandene VM namens `ipfire` – der Einzeiler ist idempotent und erstellt nichts doppelt; eine vorhandene VM wird bei Bedarf automatisch auf die korrekten Bridges umverdrahtet)
3. Lädt die aktuelle IPFire-x86_64-ISO von ipfire.org (falls noch nicht vorhanden) nach `/var/lib/vz/template/iso/`
4. Erstellt die VM: **2 vCPU, 4096 MB RAM, 16 GB Disk** auf `local-lvm`, `net0` = WAN-Bridge, `net1` = LAN-Bridge, ISO als CD-ROM, Bootreihenfolge CD zuerst, **`onboot: 1`** (reboot-sicher)
5. Startet die VM und verifiziert: läuft, `net0`/`net1` korrekt verdrahtet, `onboot` aktiv, ISO vorhanden

### Konfiguration per Umgebung (alles optional)

| Variable | Default | Bedeutung |
|---|---|---|
| `VMID` | nächste freie ID | leer lassen = automatisch; belegte ID wird abgelehnt |
| `CORES` / `MEMORY` / `DISK` | `2` / `4096` / `16` | vCPU / RAM (MB) / Disk (GB) |
| `STORAGE` | `local-lvm` | Thin-Pool für die VM-Disk |
| `WAN_BRIDGE` / `LAN_BRIDGE` | `vmbr0` / `vmbr1` | Bridges für net0 (RED) / net1 (GREEN) |
| `LAB_SINGLE_BRIDGE` | `0` | `1` = Labor-Modus erzwingen, beide NICs auf `WAN_BRIDGE` |
| `AUTO_CREATE_LAN_BRIDGE` | `1` | `1` = freie 2. Kabel-NIC erkennen und LAN-Bridge automatisch anlegen |
| `SINGLE_BRIDGE_FALLBACK` | `1` | `1` = ohne 2. NIC als Single-Bridge-Labor starten statt abzubrechen |
| `VM_HOSTNAME` | `ipfire` | VM-Name in Proxmox |
| `ISO_URL` | automatisch | feste ISO-URL statt auto-ermittelter Version |
| `DRY_RUN` | `0` | `1` = nur anzeigen, nichts ändern |

Beispiel:

```bash
LAN_BRIDGE=vmbr2 MEMORY=8192 bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/IP-Fire-Wall-Server/main/install/ipfire.sh)"
```

## Nach der Installation: Setup-Wizard (einmalig, ~5 Min.)

Das Script kann den IPFire-Setup-Assistenten nicht ersetzen – Passwörter und Zonen vergibt man einmalig interaktiv:

1. Proxmox-UI → VM `ipfire` → **Konsole** öffnen, VM bootet vom ISO
2. Wizard durchklicken: Hostname, Domain, `root`- und `admin`-Passwort, Zeitzone
3. **Netzwerk-Zonen zuordnen:** `net0` (Bridge `vmbr0`) = **RED/WAN**, `net1` (Bridge `vmbr1`) = **GREEN/LAN** – anhand der angezeigten Schnittstellen/MACs prüfen, welcher Port am Modem bzw. am Switch hängt
4. LAN-IP vergeben, z. B. `192.168.10.1/24` (darf nicht mit dem bestehenden Netz kollidieren)
5. Danach die ISO-Einbindung entfernen und Bootreihenfolge auf Disk stellen (Proxmox-UI → VM → Hardware/Options) – oder einfach so lassen, IPFire bootet nach der Installation von der Disk

Web-UI danach: **`https://<LAN-IP>:444`** (Benutzer `admin`). Dort u. a. DHCP im GREEN-Netz aktivieren und die FritzBox/zweitgerät als WLAN-/DECT-Gerät hinter IPFire betreiben, falls IPFire der Hauptrouter wird.

## Erwartete Ausgabe (Kurzform)

```
==> Naechste freie VM-ID: 120
==> IPFire-ISO: https://downloads.ipfire.org/releases/ipfire-2.x/.../ipfire-...-x86_64.iso
==> Erstelle VM 120 (ipfire): 2 vCPU, 4096 MB RAM, 16 GB auf local-lvm …
==> Starte VM 120 …
==> Verifikation ok: VM laeuft, WAN/LAN korrekt verdrahtet, onboot aktiv.
╭────────────────────────────────────────────────────────────────╮
│ IPFire-VM bereit: VMID 120 (ipfire)                            │
│ ... (Naechste Schritte: Konsole, Wizard, https://<LAN-IP>:444) │
╰────────────────────────────────────────────────────────────────╯
```

## Update

IPFire-Updates laufen **in der IPFire-Web-UI** (`System → Core Update`), nicht über dieses Script. Ein erneuter Einzeiler-Lauf ist unschädlich (idempotent, findet die VM) und stellt nur `onboot` sicher – für Updates aber nicht nötig.

## Deinstallieren

Achtung: Ist IPFire der Hauptrouter, ist das Netz ohne sie weg. Nur mit Ersatz-Router ausführen.

```bash
qm stop <VMID>            # VM-ID aus der Ausgabe bzw. qm list
qm destroy <VMID>
rm /var/lib/vz/template/iso/ipfire-*-x86_64.iso   # optional
```

## Debugging

Bei Fehlern gibt das Script die **komplette Fehlerkette** aus (Exit-Code, Zeile, letzte 40 Log-Zeilen aus `/tmp/ipfire-install.log`) und nie nur die letzte Zeile. Volle Spur:

```bash
bash -x install/ipfire.sh        # oder den Einzeiler mit bash -x davor
```

Offline testen (Mocks für `qm`/`pvesh`/`pvesm`/`ip`/`curl`, Dry-Run, Fehlfall fehlende LAN-Bridge):

```bash
./harness/run.sh
```

## Teststatus

- [x] `bash -n` + ShellCheck (`install/ipfire.sh`)
- [x] Dry-Run (erzeugt korrekten `qm create` mit WAN/LAN-Bridges, ISO, onboot)
- [x] Mock-Lauf gegen simulierten Proxmox-Host inkl. Idempotenz (2. Lauf erstellt keine zweite VM)
- [x] Szenario Single-NIC-Host: kein Abbruch, Auto-Fallback aufs Single-Bridge-Labor, interfaces-Datei unberührt
- [x] Szenario freie 2. NIC: LAN-Bridge wird automatisch angelegt (Stanza + Backup + `ifreload`), VM korrekt verdrahtet
- [x] Szenario Upgrade: Labor-VM wird beim Re-Run automatisch auf die echte LAN-Bridge umverdrahtet
- [x] Strenger Modus (`AUTO_CREATE_LAN_BRIDGE=0`, `SINGLE_BRIDGE_FALLBACK=0`): Abbruch mit erklärenden Optionen
- [ ] **Live-Lauf auf einem echten Proxmox-Host – offen.** Erfordert die Klärung der zweiten Bridge/NIC auf dem Zielhost und den Setup-Wizard in der Konsole; danach Reboot-Test (VM-Host-Reboot → IPFire startet per `onboot`, Web-UI auf `:444` wieder erreichbar).

## Lizenz & Rechtliches

- Der **Code in diesem Repository** (Installer-Script, Test-Harness, diese Doku) steht unter der [MIT-Lizenz](./LICENSE) – Copyright (c) 2026 HatchetMan111. Die Software wird „as is“ ohne jede Gewährleistung bereitgestellt; für Schäden durch Fehlkonfiguration (z. B. falsche Bridge-/Zonen-Zuordnung im Setup-Wizard) wird keine Haftung übernommen. Vor dem Einsatz Backup von Proxmox-Konfig und VMs erstellen.
- **IPFire selbst ist nicht Teil dieses Repos.** IPFire ist ein eigenes Open-Source-Projekt; es gelten die Lizenzbedingungen des IPFire-Projekts (siehe [ipfire.org](https://www.ipfire.org/)). Dieses Script enthält **keine IPFire-Binaries und kein ISO-Image** – es lädt die ISO zur Installationszeit direkt von den offiziellen Servern des IPFire-Projekts herunter. Es findet also keine Weiterverbreitung/Redistribution von IPFire über dieses Repo statt.
- **Markenhinweis:** „IPFire“ ist eine Marke der jeweiligen Rechteinhaber (IPFire-Projekt / Lightning Wire Labs). Dieses Repository ist ein inoffizielles Community-Script und steht in **keiner Verbindung zu und wird nicht vom IPFire-Projekt unterstützt**. Die Nennung dient ausschließlich der beschreibenden Kennzeichnung des installierten Zielsystems.
- **Proxmox VE** ist ein Produkt der Proxmox Server Solutions GmbH; auch hierzu besteht keine offizielle Verbindung. Community-Scripts-Stil bedeutet lediglich, dass Aufbau und Einzeiler-Aufruf dem bekannten community-scripts.github.io/ProxmoxVE-Muster folgen.

## Projektstruktur

```
IP-Fire-Wall-Server/
├── install/ipfire.sh     # der Einzeiler-Installer (VM via qm)
├── harness/run.sh        # Mock-/Dry-Run-Tests ohne Proxmox-Host
├── LICENSE               # MIT-Lizenz des Installer-Codes
└── README.md
```

Kein eigener App-Code/systemd-Service: IPFire ist das Betriebssystem der VM und bringt Web-UI, Firewall, IPS, DHCP, VPN und Updates selbst mit. Reboot-Sicherheit stellt `onboot: 1` an der VM her.
