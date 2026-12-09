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
4. Erstellt die VM: **2 vCPU, 4096 MB RAM, 16 GB Disk** auf `local-lvm`, `net0` = WAN-Bridge, `net1` = LAN-Bridge, ISO als CD-ROM an `sata2`, **UEFI-Boot (q35 + OVMF + EFI-Disk, VirtIO-SCSI)** — der UEFI-Bootweg ist Pflicht, sonst stoppt der Installer-Kernel mit `VFS: Unable to mount root fs` (s. Debugging). Bootreihenfolge CD zuerst, **`onboot: 1`** (reboot-sicher)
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

## Installation über die Proxmox-Oberfläche (GUI) Schritt für Schritt

Der Einzeiler stellt die VM nur bereit (Boot vom ISO). Die eigentliche IPFire-Installation läuft einmalig im **Installer in der Proxmox-Konsole** und besteht aus drei Phasen: (1) Partitionierung/Dateisystem, (2) Initial-Setup, (3) Netzwerk-Setup. Die Reihenfolge unten entspricht den offiziellen Schritten 3–5 der [IPFire-Dokumentation](https://www.ipfire.org/docs/installation).

### Phase 0: Konsole öffnen

1. Proxmox-Web-UI öffnen → links den Host (z. B. `ProxSmartHome`) → VM **`ipfire` (VMID 114)** auswählen
2. Oben **„Konsole“** klicken (xterm.js oder noVNC – geht beides). Die VM bootet vom ISO und zeigt das IPFire-Bootmenü: **Enter** drücken, um den Installer zu starten (serielle Konsole nur wählen, wenn man sie ausdrücklich braucht)

### Phase 1: Installer – Partitionierung und Dateisystem (ext4)

1. **Sprache** wählen (Installer-Sprache; die Web-UI später ist Deutsch/Englisch umschaltbar)
2. **Welcome → „Start installation“**, Lizenzbedingungen akzeptieren
3. **Partitioning and Formatting:** Der Installer formatiert die ausgewählte Disk komplett (**alle Daten auf der VM-Disk werden gelöscht** — in dieser VM ist das unkritisch, es ist eine frische 16-GB-Disk). Hat die VM nur eine Disk, wird sie automatisch genommen; bei mehreren Disks die `scsi0` (16 GB) wählen
4. **Filesystem options – hier `ext4` wählen.** Zur Auswahl stehen laut offizieller Doku:
   - **`ext4` (empfohlen)** – Standard-Dateisystem, ausgetestet und stabil; die richtige Wahl für diese VM
   - `XFS` – robustes Server-Dateisystem, ebenfalls möglich, aber unnötig für eine Firewall-VM
   - `BTRFS` – als **experimentell** markiert (Copy-on-Write); für eine produktive Firewall **nicht** wählen
5. Der Installer partitioniert, formatiert (**ext4** auf der Datenpartition) und kopiert das System. Danach kommt die Aufforderung zum **Reboot**

> **Wichtig nach dem Reboot:** Damit die VM garantiert von der installierten Disk startet statt wieder im ISO-Installer zu landen, in der Proxmox-UI bei der VM einmalig die Bootreihenfolge umstellen: **VM → Optionen → Bootreihenfolge** → `scsi0` (Festplatte) an erste Stelle ziehen — oder unter **Hardware** das CD-ROM-Laufwerk (`sata2`, das IPFire-ISO) entfernen/deaktivieren und die VM neu starten. **UEFI (OVMF/q35) dabei unbedingt aktiv lassen** — mit SeaBIOS-Klassikboot startet der IPFire-Installer in eine Kernel-Panic (s. Debugging).

### Phase 2: Initial-Setup (Step 4 der offiziellen Doku)

Nach dem Reboot startet IPFire von Disk und fragt der Reihe nach ab:

1. **Keyboard mapping:** Tastaturlayout wählen (deutsch = `de`/`German`)
2. **Timezone:** `Europe/Berlin`
3. **Hostname:** z. B. `ipfire`
4. **Domain Name:** z. B. `lan` (oder `localdomain`)
5. **Passwörter (zwei getrennte Bildschirme):**
   - `root`-Passwort – nur für die Kommandozeile (Konsole/SSH), **nicht** für die Web-UI. Tipp zum Tippen: Es werden **keine Zeichen angezeigt**, einfach blind tippen und Enter; max. 50 Zeichen
   - `admin`-Passwort – für die **Web-UI** (das ist der Login, den man später täglich braucht)
   - Starke, unterschiedliche Passwörter wählen und beide **dokumentieren** (Passwortmanager) — ohne sie kommt man weder ins Web-UI noch auf die Konsole

### Phase 3: Netzwerk-Setup (Step 5 der offiziellen Doku)

1. **Network configuration type:** `GREEN + RED` wählen (zwei Netze: GREEN = LAN innen, RED = WAN/Internet außen) — exakt die Topologie, die dieses Script mit zwei NICs liefert
2. **NICs zuordnen (Drivers and card assignments):** Jede Zone braucht eine Netzwerkkarte. Der Wizard listet die gefundenen Karten mit MAC-Adressen. Die Zuordnung muss stimmen:
   - **RED** = die VM-NIC `net0` (Bridge `vmbr0` bzw. `vmbr1` im Produktiv-Aufbau, s. u.) → Kabel zum Modem/ONT bzw. zum WAN-Port des vorhandenen Routers
   - **GREEN** = die VM-NIC `net1` (Bridge `vmbr1` bzw. `vmbr0`) → Kabel zum LAN-Switch
   - **So prüft man die MACs:** In der Proxmox-UI unter **VM → Hardware** stehen bei `net0`/`net1` die MAC-Adressen. Diese mit der Liste im Wizard abgleichen, statt zu raten
   - **Im Single-Bridge-Labor** (nur eine physische NIC am Host, beide VM-NICs auf `vmbr0`) ist die Zuordnung egal, weil beide Karten am selben Segment hängen — das ist nur zum Testen gedacht, nicht produktiv
   - Offizieller Praxistipp der Doku: Wenn nach der Installation nichts ins Internet geht, sind meist die Kabel vertauscht — einfach RED/GREEN-Kabel tauschen (Modem ggf. kurz neu starten, es erkennt die neue MAC als neues Gerät)
3. **GREEN-Adresse setzen:** z. B. `192.168.10.1` mit Maske `255.255.255.0` (Standard: `.1` im LAN-Bereich). Wichtig: Diese IP darf **nicht** im bestehenden Host-/Heimnetz liegen (bei ProxSmartHome ist das `10.120.1.0/24`, also kein Konflikt mit `192.168.10.0/24`)
4. **RED-Adresse/Verbindungstyp:** Hängt RED hinter der bestehenden FritzBox (Test-/Zwischenbetrieb), Verbindungstyp **DHCP** wählen — IPFire bezieht dann seine WAN-IP von der FritzBox (Doppel-NAT, für Tests ok). Erst im Produktiv-Umbau (Modem im Bridge-Mode direkt an RED) kommen die ISP-Zugangsdaten bzw. statischen Werte vom Provider hierher
5. **DHCP-Server für GREEN aktivieren:** Haken setzen und einen Bereich **innerhalb** des GREEN-Subnetzes eintragen, z. B. `192.168.10.100`–`192.168.10.200`. Weder die `.1` (IPFire selbst) noch die `.255` (Broadcast) dürfen im Bereich liegen. Als DNS für die Clients die GREEN-IP von IPFire eintragen (IPFire betreibt einen DNS-Proxy)

### Die Interface-Kette: von der Buchse bis zur Zone (Merkschema)

Eine IPFire-„Schnittstelle“ besteht aus **vier Stufen hintereinander** — wenn es nicht läuft, ist fast immer eine Stufe falsch verdrahtet:

`physische Buchse am Host → Proxmox-Bridge (vmbrX) → VM-Netzwerkkarte (net0/net1, VirtIO mit fester MAC) → IPFire-Zone (red0/green0) mit IP-Einstellung`

**Merksätze vorab:**

- Die **Bridge in Proxmox bekommt keine IP** (Ausnahme: die Management-Bridge `vmbr0` mit der Host-IP). IP-Adressen vergeben **nur** IPFire (RED/GREEN) und der DHCP-Server.
- Die **MAC-Adressen der VM-NICs bleiben gleich**, wenn man später Bridges umverdrahtet. Deshalb gilt: Die Zuordnung im Wizard wird **einmal** richtig gemacht (nach MAC) und bleibt danach gültig.

#### Jetzt: Labor mit einer physischen NIC (ProxSmartHome, VM 114)

| Stufe | RED (WAN-Seite) | GREEN (LAN-Seite) |
|---|---|---|
| Physische Buchse | `enp1s0` — dasselbe Kabel (zum LAN-Switch/FritzBox-LAN) | `enp1s0` — dasselbe Kabel |
| Proxmox-Bridge | `vmbr0` (trägt die Management-IP `10.120.1.11/24`) | `vmbr0` (dieselbe Bridge) |
| VM-NIC (VirtIO) | `net0` — MAC `BC:24:11:4C:7A:0F` | `net1` — MAC `BC:24:11:18:C8:6C` |
| IPFire-Zone | **RED** (`red0`): Verbindungstyp **DHCP** → bekommt eine IP aus dem FritzBox-Netz | **GREEN** (`green0`): statisch `192.168.10.1/24`, DHCP-Server aktiv (`192.168.10.100–200`) |

Im Labor hängen RED und GREEN also am selben Kabel — trotzdem im Wizard **bewusst nach MAC zuordnen** (`…7A:0F` = RED, `…18:C8:6C` = GREEN). Dann bleibt die Zuordnung auch nach dem Produktiv-Umbau korrekt, ohne dass man den Wizard wiederholen muss. Test-Clients im Labor bekommen eine statische IP aus `192.168.10.0/24` mit Gateway/DNS `192.168.10.1`.

#### Später: Produktiv mit zwei physischen NICs (empfohlene Aufteilung für ProxSmartHome)

| Stufe | RED (WAN-Seite) | GREEN (LAN-Seite) |
|---|---|---|
| Physische Buchse | **neue 2. NIC** (z. B. `enp2s0` oder USB-NIC) ← Kabel vom **Modem/ONT** (Bridge-Mode) | **`enp1s0`** (bestehend) ← Kabel zum **LAN-Switch** |
| Proxmox-Bridge | `vmbr1` (**keine IP**, nur der Port) | `vmbr0` (LAN + Proxmox-Management, IP erst nach erfolgreichem Test auf `192.168.10.11/24` umstellen) |
| VM-NIC (VirtIO) | `net0` — MAC `BC:24:11:4C:7A:0F` | `net1` — MAC `BC:24:11:18:C8:6C` |
| IPFire-Zone | **RED** (`red0`): Verbindungstyp nach Anschlussart — **DHCP** hinter Router-Modem, **PPPoE** bei DSL/ONT mit Provider-Zugangsdaten, **Static** nur mit fester IP + Gateway des Providers | **GREEN** (`green0`): statisch `192.168.10.1/255.255.255.0`, DHCP-Server aktiv, Bereich z. B. `192.168.10.100–200`, DNS der Clients = `192.168.10.1` |

Die Host-Seite sieht danach in `/etc/network/interfaces` so aus (die `vmbr1`-Stanza legt das Script automatisch mit Backup an; `vmbr0` bleibt bis zum Management-Umzug unverändert):

```text
iface enp1s0 inet manual

auto vmbr0
iface vmbr0 inet static
        address 10.120.1.11/24        # spaeter: 192.168.10.11/24, Gateway 192.168.10.1
        gateway 10.120.1.1            # spaeter: 192.168.10.1
        bridge-ports enp1s0

auto vmbr1
iface vmbr1 inet manual               # keine IP! reine Durchleitung zur VM (RED)
        bridge-ports enp2s0           # hier steht die neue 2. NIC (Name je nach Host)
        bridge-stp off
        bridge-fd 0
```

**Checkliste im Wizard (Reihenfolge):** 1) Typ `GREEN + RED` → 2) RED = MAC von `net0`, GREEN = MAC von `net1` → 3) GREEN-IP/Maske → 4) RED-Typ (DHCP im Labor / PPPoE oder Static produktiv) → 5) DHCP-Server GREEN an + Bereich + DNS = GREEN-IP. **Danach prüfen:** In der IPFire-Web-UI unter *Status* die Interface-Übersicht (`red0`/`green0` mit Link) bzw. auf der Konsole `ip addr` — dort müssen `red0` und `green0` auftauchen (die Namen sind IPFire-intern, nicht `eth0`). Weitere Zonen (BLUE=WLAN, ORANGE=DMZ) erst wählen, wenn dafür auch eine dritte NIC/drittes VLAN existiert — für den Start genügen RED+GREEN.

### Phase 4: Anmelden und Prüfen

1. Browser öffnen: **`https://<GREEN-IP>:444`** (z. B. `https://192.168.10.1:444`), Zertifikatswarnung akzeptieren, Login mit Benutzer **`admin`** + Phase-2-Passwort
2. **Wichtig:** Der PC, von dem man sich einloggt, muss sich im **GREEN-Netz** befinden (gleicher Switch wie GREEN bzw. im Labor eine Test-IP aus `192.168.10.0/24` mit Gateway `192.168.10.1` vergeben) — sonst ist die Web-UI nicht erreichbar, das ist kein Fehler
3. Im Web-UI: `System → Core Update` auf „keine Updates verfügbar“ prüfen, unter **Backup** ein erstes Backup anlegen/herunterladen, danach die FritzBox hinter GREEN nur noch als WLAN-/DECT-Gerät betreiben (eigenen DHCP in der FritzBox aus)

Offizielle Vertiefung: [Step 3 – Run the installer](https://www.ipfire.org/docs/installation/step3) · [Step 4 – Initial setup](https://www.ipfire.org/docs/installation/step4) · [Step 5 – Network Setup](https://www.ipfire.org/docs/installation/step5)

---

## Zweite LAN-Schnittstelle in Proxmox (GUI) — warum sie nötig ist und wie man sie anlegt

### Warum überhaupt eine zweite Schnittstelle?

Eine Firewall braucht **zwei getrennte Netzwerke**: außen RED (zum Modem/Internet) und innen GREEN (zum Heimnetz/Switch). Pro physischem Netzwerkpfad braucht der Host eine eigene Bridge. Ein Host mit nur einer Kabel-NIC kann deshalb nur das Labor (beide VM-NICs auf einer Bridge) betreiben — produktiv braucht es eine **zweite physische NIC** (PCIe, M.2 oder USB-Ethernet, z. B. USB 3.0 mit AX88179/RTL8153-Chipsatz). Die im Host vorhandene WLAN-Karte ist dafür ungeeignet.

### Automatisch (Standardweg dieses Scripts)

Der Einzeiler erkennt eine freie zweite Kabel-NIC selbst und legt die Bridge an — in der GUI ist dann nichts zu tun (s. Abschnitt „Netzwerk: so viel wie möglich wird abgenommen“ weiter oben). Manuell anlegen muss man nur, wenn `AUTO_CREATE_LAN_BRIDGE=0` gesetzt war oder man die Bridge aus anderen Gründen selbst definieren will (z. B. VLAN-Trunk).

### Manuell über die Proxmox-Oberfläche

1. **Zweite NIC einstecken/einbauen** und Netzwerkkabel **noch nicht** am Modem einstecken (für die Einrichtung ist kein Link nötig). In der Proxmox-UI: **Host auswählen → „Netzwerk“** (Network). Die neue Karte erscheint in der Liste (z. B. `enp2s0`), die vorhandene Management-Karte (`enp1s0`, in `vmbr0`) bleibt unverändert
2. Oberhalb der Liste auf **„Erstellen“ (Create) → „Linux Bridge“** klicken
3. Im Dialog ausfüllen:
   - **Name:** `vmbr1`
   - **Bridge Ports:** die neue NIC auswählen (z. B. `enp2s0`) — nur diese eine, **keine** IP-Adresse/CIDR und **kein** Gateway eintragen (die Bridge ist reiner Port für die VM, IPFire auf RED/GREEN vergibt die Adressen)
   - **VLAN-aware:** nur aktivieren, wenn am anderen Ende ein VLAN-Trunk (managed Switch) existiert; im Normalfall aus lassen
   - **STP / Bridge FD:** Standardwerte übernehmen (STP aus ist für eine dedizierte VM-Bridge üblich)
4. **„Erstellen/Ausführen“** bestätigen — die Bridge erscheint als *pending*; oben rechts auf **„Konfiguration anwenden“ (Apply Configuration)** klicken. Proxmox schreibt die Bridge persistent in `/etc/network/interfaces`, aktiviert sie live und verifiziert sie. Eine neue Bridge an einer ungenutzten NIC stört den laufenden Betrieb (Management auf `vmbr0`) nicht
5. **VM-NIC zuordnen:** Die Installer-VM hat bereits `net0` (RED) und `net1` (GREEN). Falls man eine NIC später manuell ergänzen will: VM **zuerst herunterfahren**, dann **VM → Hardware → Hinzufügen → Netzwerkgerät**: Bridge = `vmbr1`, Modell = `VirtIO (paravirtualisiert)`, VLAN-Tag nur bei Trunk. OS-seitig erkennt IPFire die neue Karte erst nach einem Neustart der VM bzw. nach erneutem Durchlaufen des Netzwerk-Setup (`setup` auf der IPFire-Konsole)

### Verkabelung & Produktiv-Umbau (am Beispiel ProxSmartHome)

Ausgangslage dort: `enp1s0`/`vmbr0` ist heute LAN **und** Proxmox-Management (`10.120.1.11/24`). Die neue zweite NIC wird deshalb die **WAN**-Seite:

```
ONT / Modem (Bridge-Mode) ──Kabel──▶ NIC2 (neu) ── vmbr1 ──▶ VM net0 = RED
LAN-Switch ◀──Kabel── NIC1 enp1s0 ── vmbr0 ────────────────▶ VM net1 = GREEN
                              (Proxmox-Management + Heimnetz)
```

Reihenfolge (lockout-sicher, erst testen, dann schalten):

1. Zweite NIC einbauen/einstecken, Kabel vom Modem (Bridge-Mode) an diese NIC — **noch nichts umstecken**
2. VM `ipfire` in der GUI **herunterfahren** (Shutdown), dann Einzeiler mit vertauschten Bridges erneut laufen lassen — er legt `vmbr1` an und verdrahtet die VM um:

   ```bash
   WAN_BRIDGE=vmbr1 LAN_BRIDGE=vmbr0 bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/IP-Fire-Wall-Server/main/install/ipfire.sh)"
   ```

3. VM wieder starten; ist RED/GREEN im Wizard vertauscht worden, Zuordnung per MAC (Phase 3) korrigieren oder Kabel tauschen
4. Test: ein Gerät mit statischer IP aus dem GREEN-Subnetz (z. B. `192.168.10.50/24`, Gateway/DNS = `192.168.10.1`) an den LAN-Switch hängen → IPFire-Web-UI `:444` und Internet müssen laufen
5. **Erst danach** die Proxmox-Management-IP von `vmbr0` in das neue GREEN-Subnetz umziehen (z. B. `192.168.10.11/24`, Gateway `192.168.10.1`) — im GUI-Dialog des Host-Netzwerks (**Netzwerk → vmbr0 → Bearbeiten**) und mit **Apply Configuration** übernehmen, idealerweise mit offener Proxmox-Konsole als Rückfallebene. Bis dahin bleibt Proxmox über die alte `10.120.1.11` erreichbar, solange das alte Netz am Switch hängt
6. FritzBox hinter den LAN-Switch hängen und zu WLAN-/Telefon-Gerät degradieren (eigenen DHCP der FritzBox aus, IPFire-DHCP auf GREEN ist dann die einzige Adressvergabe)

Alternativ (klassische Standard-Topologie, wenn das Modem an der ersten NIC hängt): `vmbr0` = WAN-Bridge (ohne Management-IP, nur ans Modem), `vmbr1` = LAN-Bridge an der zweiten NIC, Management über eine dritte NIC oder ein Management-VLAN — dann einfach den Einzeiler mit den Standardwerten (`WAN_BRIDGE=vmbr0 LAN_BRIDGE=vmbr1`) laufen lassen. **Das Proxmox-Management darf niemals auf der RED/WAN-Bridge landen.**

Initiale Zwischenlösung ohne Umbau (Testbetrieb): FritzBox bleibt am Netz, ihr LAN-Port geht an RED der Labor-VM (beide VM-NICs auf `vmbr0`, RED per DHCP) — damit kann man Web-UI, Regeln und Updates schon komplett durchspielen, bevor irgendetwas umverkabelt wird.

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

### Bekanntes Problem: Kernel-Panic `VFS: Unable to mount root fs on unknown-block(0,0)`

**Symptom:** Die VM bootet vom ISO, nach etwa einer halben Sekunde Kernel-Boot erscheint `Kernel panic - not syncing: VFS: Unable to mount root fs on unknown-block(0,0)` und der Installer startet nie.

**Ursache (live diagnostiziert, VM 114 auf Proxmox VE 10.1/QEMU 10.1):** Der IPFire-Installer-Kernel (6.18-ipfire) bekommt sein Installer-Rootfs als zstd-komprimiertes Initrd (`instroot`, 54 MB). Über den klassischen SeaBIOS/Syslinux-Bootpfad (IDE-CD + Default-SCSI-Controller) wird das Initrd in dieser QEMU-Kombination nicht sauber entpackt/gemountet — die ISO selbst ist dabei intakt (MD5 von `distro.img` gegen die Prüfsumme in der ISO geprüft). Auch ein Wechsel IDE→SATA-CD allein hilft nicht.

**Fix (ist im Installer-Script jetzt Standard):** VM auf **UEFI** stellen — Machine `q35`, BIOS `OVMF` mit EFI-Disk, VirtIO-SCSI-Controller (`virtio-scsi-single`) und ISO als SATA-CD (`sata2`). Dann bootet GRUB von der ISO, der Installer mountet die Verteilung von `/dev/sr0` und erreicht fehlerfrei die Sprachauswahl. Von Hand in der GUI umstellen: VM herunterfahren → **Hardware**: CD-ROM entfernen, SATA-CD hinzufügen, SCSI-Controller auf VirtIO-SCSI stellen → **Optionen**: Machine `q35`, BIOS `OVMF (UEFI)`, Bootreihenfolge `sata2` vor `scsi0`. **Niemals zurück auf SeaBIOS wechseln**, sonst kommt die Panic wieder.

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
- [x] **Live-Lauf auf ProxSmartHome (VM 114):** Einzeiler erstellt die VM im Single-Bridge-Labor; Kernel-Panic im SeaBIOS-Bootweg per Screenshot/MD5-Check diagnostiziert und per UEFI/q35/VirtIO-SCSI/SATA-CD behoben — Installer erreicht die Sprach-/Welcome-Stufe (Screenshot-verifiziert). Script-Defaults sind entsprechend angepasst
- [ ] **Offen:** Wizard-Abschluss in der Konsole (ext4, RED/GREEN, Passwörter) + Reboot-Test (VM-Host-Reboot → IPFire startet per `onboot`, Web-UI auf `:444` wieder erreichbar) + Produktiv-Umbau mit zweiter NIC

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
