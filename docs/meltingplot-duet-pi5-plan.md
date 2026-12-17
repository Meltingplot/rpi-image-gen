# Plan: Meltingplot A/B-Image „duet-pi5“ (Phase 1) mit rpi-image-gen

## Kontext

Im Vorgriff auf die EU-Maschinenverordnung sollen die Drucker-Rechner (je Drucker: Pi5 HMI inkl. Kameramodul via `motion`, Pi5 Duet3D-DSF) als A/B-Images mit Rollback, später Secure Boot und OTA-Updates über Raspberry Pi Connect ausgeliefert werden. Ein separates Kamera-Pi gibt es nicht mehr. Phase 1 bildet **DuetPi Lite (trixie, ohne GUI)** für einen **Pi5 am Duet3-Board** auf dem `image-rota`-Layout von rpi-image-gen ab. RPi Connect soll auf jedem Image automatisch aktiv und mit dem Meltingplot-Account verknüpft sein.

Ergebnisse der Recherche, die den Plan prägen:

- rpi-image-gen (dieses Repo, v2/YAML) bringt alles Nötige mit: A/B-Layout `image-rota` ([image/gpt/ab_userdata/image.yaml](image/gpt/ab_userdata/image.yaml)), Slot-Mapper mit tryboot ([layer/rpi/device/ab-slots.yaml](layer/rpi/device/ab-slots.yaml)), `rpi-connect-lite` + `rpi-connect-ota` ([layer/rpi/device/services/](layer/rpi/device/services/)), OTA-Bundle-Erzeugung (`<image>.update.tar.zst`), IDP-Archiv für rpi-sb-provisioner (Secure Boot später), SBOM.
- DuetPi (pi-gen, Branch trixie, geklont im Scratchpad `duetpi/`) besteht im Kern aus: Apt-Repo `https://pkg.duet3d.com/ stable armv7` (arm64-Index unter `dists/stable/armv7/binary-arm64/`; Release Candidates liegen in der Suite `unstable`), Paketen `duetsoftwareframework` + `duetpimanagementplugin`, `dtparam=spi=on`, `spidev bufsiz=8192`, `kernel.panic=1`, avahi-Service, Aktivierung von `duetcontrolserver duetwebserver duetpluginservice(-root)`, User in Gruppe `dsf`, Default-`config.g`, RRF-/DWC-Download von GitHub nach `/boot/firmware`.
- Das Debian-Paket `reprapfirmware` (Abhängigkeit von `duetsoftwareframework`) liefert die Duet-Board-Firmware bereits nach `/opt/dsf/sd/firmware`; `duetwebcontrol` liefert DWC nach `/opt/dsf/dwc`. Der GitHub-Download aus DuetPi entfällt damit. **Korrektur (2026-09-11):** `AutoUpdateFirmware` in `config.json` wird von DCS 3.7 nirgends ausgewertet; DSF flasht von sich aus nie. Der Versionsvergleich läuft nur in `DuetControlServer -u` (Update-Modus), den DuetPi aus dem Postinst von `reprapfirmware` aufruft und den unser Image per `mp-dsf-firmware.service` nach dem Commit des Slots aufruft. Ohne Terminal auf stdin flasht `-u` alle abweichenden Boards ohne Rückfrage; die Y/n-Frage erscheint nur interaktiv.
- **DuetWebServer liefert DWC aus dem virtuellen `www`-Verzeichnis** des Objektmodells (`directories.web` = `0:/www` → `/opt/dsf/sd/www`, per `ResolvePath` von DCS aufgelöst); `/opt/dsf/dwc` ist nur der `DefaultWebDirectory`-Fallback, wenn DCS nicht erreichbar ist. DWC-Plugin-Dateien werden vom PluginService ebenfalls nach `/opt/dsf/sd/www` kopiert. `/opt/dsf/sd/www` muss daher im Image die DWC-Dateien enthalten **und** slot-übergreifend beschreibbar sein.
- Die Basis-Suite setzt `APT::Install-Recommends=false` → `duetpluginservice` (nur Recommends) muss explizit gelistet werden, wenn gewünscht.
- **Stolperstein Immutable Root:** `/`, `/opt`, `/boot/firmware` sind read-only (erofs). DSF schreibt nach `/opt/dsf/sd`. Slot-übergreifende Verzeichnisse werden per `/etc/rpi-image-gen/slot-shared.d/*.conf` gebunden, aber `rpi-persistent-shared-init` ([image.d/postbuild.overlay/usr/sbin/rpi-persistent-shared-init](image/gpt/ab_userdata/image.d/postbuild.overlay/usr/sbin/rpi-persistent-shared-init)) rsynct **bei jedem Boot mit `--checksum`** vom Image-Pfad nach `/persistent/shared/<pfad>` → im Image liegende Dateien überschreiben Nutzeränderungen. Daher: Nutzerdaten-Pfade im Image leer lassen, Skelett separat ablegen, per Oneshot ohne Überschreiben seeden.
- **Drucker-Konfiguration aus `Meltingplot/chx350-config`** (Branch `3.7`, aktuell identisch mit `3.6`, Commit `a889995`): `sys/`, `macros/`, `filaments/` sollen **fest im Image** liegen, damit Nutzer sie nicht überschreiben. Bisher übernimmt das DWC/DSF-Plugin `MeltingplotConfig` (`dwc-meltingplot-config`) den Git-Sync mit einer Schutzliste maschinenlokaler Dateien. Im A/B-Image ersetzt die Boot-Push-Semantik von `rpi-persistent-shared-init` genau diesen Sync: Repo-Dateien liegen im Image unter `/opt/dsf/sd/{sys,macros,filaments}`, werden bei jedem Boot per Checksum nach `/persistent/shared/...` geschrieben (Nutzeränderungen sind nach dem nächsten Boot weg, OTA liefert neue Stände), während die **Schutzliste des Plugins** (`sys/config-override.g`, `sys/meltingplot/{machine-override,dsf-config-override.g,global-override.g}`, `filaments/*/config-override.g`, `filaments/*/temps.g`) sowie alle maschinenlokal erzeugten Dateien (`nozzle<n>.g`, `last-filament-temp.g`, `config-auto-*.g`, `nozzle-<key>.g`, `szp_*_calibration_*.g`, `heightmap.g`, `dwc-settings.json`) **nicht** im Image liegen und nur einmalig geseedet werden.
- Das Plugin `MeltingplotConfig` ist ein SBC-Plugin (Python-Daemon, braucht `git`, `launchProcesses`); seine Aufgabe (Config-Sync) übernimmt das OTA-Update. Es wird im Duet-Image nicht installiert.
- **`Vigil` (`Meltingplot/dwc-vigil`) wird vorinstalliert ausgeliefert.** Es ist ebenfalls ein SBC-Plugin: `sbcExecutable: vigil-daemon.py`, `sbcPythonDependencies: [dsf-python]`, Rechte `commandExecution, objectModelReadWrite, registerHttpEndpoints, fileSystemAccess` (kein `launchProcesses`, kein SuperUser). Daten liegen unter `/opt/dsf/sd/Vigil/` (`vigil_data.json` + Backup/Parität, Monats-History). DSF startet Python-Plugins aus der dsf-Instanz des PluginService via `/bin/bash -c "<plugindir>/venv/bin/python <exe>"`. Release-Zips heißen `Vigil-<ver>-dwc36.zip` / `-dwc37.zip`; Pre-Release `v1.3.0-beta.1` (2026-09-10) liefert erstmals ein `-dwc37`-Asset.
- **Plugin-Policy präzisiert:** Von Meltingplot im Image ausgelieferte SBC-Plugins (aktuell Vigil) dürfen laufen; nachträglich installierte Plugins dürfen nur reine DWC-Plugins sein. Durchsetzung per AppArmor-Kette, die Python-Prozesse des PluginService nur die freigegebenen Plugin-Verzeichnisse lesen lässt (s. `mp-dsf`).
- **Stolperstein UIDs:** `dsf` wird vom Postinst via `systemd-sysusers` mit dynamischer UID angelegt; zwischen Builds kann sie sich ändern → Dateien auf `/persistent` gehörten nach OTA dem falschen User. Lösung: `dsf` mit fester UID 992 (wie DuetPi) und GID 986 (die Gruppe, die die Geräte seit dem ersten Image tragen; 992 ist dort `kvm`) in einem `essential-hook` vor der Paketinstallation anlegen (sysusers wird dann zum No-op). `user1uid/gid` ebenfalls pinnen.
- `IGconf_device_storage_type` beeinflusst nur das IDP-Dokument (Zielgerät für rpi-sb-provisioner) und eMMC-Write-Protect, nicht das Image (Root wird über GPT-PARTLABEL `system_a/b` gefunden). **Ein Image läuft auf SD und NVMe.** Der Pi5-Trait setzt kein `hw:storage:nvme`; `storage_type: nvme` braucht später einen Trait-Override, nur für die Provisionierung.
- Netzwerk am Duet-Pi: statische IP 10.42.0.2/24, Gateway + DNS 10.42.0.1 (HMI-Pi), WLAN/BT aus. **Empfehlung: systemd-networkd** (minbase-Default, eine statische `.network`-Datei im Image, kein Laufzeitzustand, kleiner). NetworkManager lohnt nur bei Laufzeit-Umkonfiguration (M587/Management-Plugin), was hier nicht gewünscht ist.
- image-rota erlaubt nur `class` `cm4|pi4|cm5|pi5`; da beide verbleibenden Ziele Pi5 sind, ist das unkritisch.

Entscheidungen des Users: **nie Passwort-Login** auf den Geräten (Konto gesperrt, SSH nur mit Key via `ssh.pubkey_only: y`, deshalb `user1sudo: nopasswd`; der Layer `device-user-admin` warnt bei nopasswd ohne Passwort nur, bricht nicht ab. **Geändert (2026-09-28, Entscheidung User):** `meltingplot` ist das Konto, unter dem Raspberry Pi Connect läuft, die Connect-Shell also von überall erreichbar; es bekommt keine Rechte mehr (`user1groups: adm`, `user1sudo: passwd` ohne Passwort, damit sudo installiert bleibt, aber für `meltingplot` nie greift). Root nur über das Administratorkonto `mpadmin` aus dem Layer `mp-admin`: SSH mit einem Key aus `keys/mpadmin.keys` (Nitrokey), nur aus dem Druckernetz, nie vom Gerät selbst, dann `sudo` ohne Passwort); Projekt **innerhalb** von rpi-image-gen; **DSF/RRF 3.7, aktuell `3.7.0~rc.1`** aus der Suite `unstable` (Stand 2026-09-10: `duetsoftwareframework 3.7.0~rc.1` hängt exakt von `duetcontrolserver/duettools/duetwebserver/duetwebcontrol = 3.7.0~rc.1`, `duetsd = 1.1.0`, `reprapfirmware 3.7.0~rc.1-N`); RRF-Firmware **versionsgepinnt bündeln** (erfüllt durch gepinntes `reprapfirmware`-Paket); **ein Image für SD und NVMe**; networkd oder NM (→ networkd); **`duetpimanagementplugin` wird nicht installiert** (liefert Funktionen wie apt-Updates, WLAN-/Hostname-Verwaltung, FTP/Telnet, die nicht gewollt sind und auf dem Immutable Root nicht funktionieren). Linux-Username **`meltingplot`**, UID/GID 1000 (bestätigt).

## Zielstruktur (neu, alles unter `meltingplot/` in diesem Repo)

Gebaut wird mit `./rpi-image-gen build -S ./meltingplot -c duet-pi5.yaml` (`-c` relativ zu `<src>/config`; Suchpfade `-S`: `config/`, `layer/`, `hooks/`, `rootfs-overlay/`; vgl. [examples/ota/](examples/ota/), [examples/webkiosk/](examples/webkiosk/)).

```
meltingplot/
  README.md                          Build/Flash/OTA/Rollback-Anleitung
  .gitignore                         secrets/, .cache/
  config/
    mp-base.yaml                     gemeinsam für alle Ziele: image-rota, User, SSH, Connect, Größen
    duet-pi5.yaml                    Phase-1-Ziel (include mp-base.yaml)
  layer/
    mp-suite-trixie.yaml             Basis-Suite ohne WLAN (Ersatz für trixie-minbase)
    mp-net-static.yaml               statisches eth0, WLAN/BT aus, NTP → HMI
    mp-connect.yaml                  rpi-connect-lite + rpi-connect-ota
    mp-identity.yaml                 First-Boot: Identity-Datei von /bootfs übernehmen, Hostname, /persistent vergrößern
    mp-identity.d/customize.overlay/ mp-identity.service, mp-hostname.service, mp-growfs.service + Skripte unter /usr/sbin/ (inkl. mp-set-printer-name)
    mp-watchdog.yaml (+ .d/)         Hardware-Watchdog per systemd mit 15 s, für Duet-Pi und HMI über mp-base.yaml (2026-11-03)
    mp-duet-hw.yaml                  Pi-seitige SPI-Anbindung (config.txt, spidev, sysctl)
    mp-duet-hw.d/customize.overlay/  etc/sysctl.d/10-panic.conf (spidev.bufsiz=8192 in der Kernel-Kommandozeile)
    mp-dsf.yaml                      Duet3D-Repo, DSF-Pakete (gepinnt), Persistenz, Seeding
    mp-dsf.d/
      apt/duet3d.sources             DEB822 (X-IG-Signed-By: /usr/share/keyrings/duet3d.gpg)
      apt/duet3d.gpg                 aus DuetPi stage-dsf/01-dsf/files/duet3d.gpg
      protected.list                 maschinenlokale Dateien (Schutzliste, s. Persistenz)
      skel/conf/plugins.txt          Autostart-Liste, Inhalt `Vigil` (wird geseedet, nie überschrieben)
      (Vigil-Zip wird beim Bauen aus dem GitHub-Release geladen und per sha256 geprüft, kein Asset im Repo)
      customize.overlay/etc/apparmor.d/opt.dsf.bin.DuetPluginService   Profilkette PluginService → bash → python
      customize.overlay/etc/rpi-image-gen/slot-shared.d/dsf.conf
      customize.overlay/etc/systemd/system/duetpluginservice.service.d/mp-harden.conf (+ -root)
      customize.overlay/etc/avahi/services/duet3.service
      customize.overlay/usr/lib/systemd/system/mp-dsf-seed.service
      customize.overlay/usr/lib/systemd/system/duetcontrolserver.service.d/mp.conf
      customize.overlay/usr/sbin/mp-dsf-seed
      hooks/postbuild50-dsf-assert   Build-Zeit-Prüfungen
  hooks/prebuild05-mp-release-gate   finales artefact.version (ohne Suffix) nur mit finalen Pins
  hooks/deploy20-mp-release          schreibt release.json + SHA256SUMS ins Deploy-Verzeichnis
  keys/authorized_keys               öffentliche SSH-Keys der Meltingplot-Admins (kein Geheimnis, wird committet)
  chx350-config/                     git-Submodule Meltingplot/chx350-config, Branch 3.7 (Commit gepinnt)
  identity.conf.example              Vorlage für die Inbetriebnahme-Datei auf BOOTCONFIG
.github/workflows/meltingplot-duet-pi5.yml   CI-Build + GitHub-Release (s. Release-Pipeline)
```

Das Repo ist ein **öffentlicher** Fork `Meltingplot/rpi-image-gen` (Branch `meltingplot`, Upstream per Merge nachgezogen): GitHub Releases dienen als OTA-Hosting, daher dürfen keinerlei Geheimnisse im Baum liegen (Auth-Keys kommen erst bei der Inbetriebnahme aufs Gerät, s.u.).

## Konfiguration

### `config/mp-base.yaml`

```yaml
device:
  layer: rpi5
  user1: meltingplot
  user1uid: 1000
  user1gid: 1000
  user1groups: adm            # Connect-Konto ohne Rechte (seit 2026-09-28; vorher adm,dialout,plugdev,spi,i2c,gpio,video,render,dsf)
  user1sudo: passwd            # seit 2026-09-28 (vorher nopasswd): Konto bleibt gesperrt, sudo fragt ein Passwort, das es nicht gibt; Root nur über mpadmin (mp-admin)
  hostname: mp-unset           # wird zur Laufzeit gesetzt (s. mp-identity)
  storage_type: sd             # nur IDP-Metadatum; Image läuft auch auf NVMe

image:
  layer: image-rota
  rootfs_type: erofs
  boot_part_size: 128M
  system_part_size: 1G         # minbase ~400M + DSF/.NET/DWC ~200M + Reserve für HMI-Wiederverwendung
  data_part_size: 4G           # /persistent: G-Codes, Logs, DSF-SD; bei Bedarf 8G

ssh:
  pubkey_user1: ${@SRCROOT}/keys/authorized_keys
  pubkey_only: y

connect:
  on: y                        # kein authkey im Build; kommt per identity.conf bei der Inbetriebnahme

artefact:
  version: 0.0.0-dev.$(date -u +%Y%m%d%H%M)   # lokale Builds sind immer Dev-Stände; CI überschreibt per Tag

layer:
  suite: mp-suite-trixie
  connect: mp-connect
  identity: mp-identity
```

Hinweise: `data_part_size` ist nur die Startgröße im Image. Raspberry Pi OS vergrößert sein Root-FS beim ersten Boot über die eigene `resize`-Logik in `cmdline.txt` (unabhängig vom Imager); rpi-image-gen bringt nichts Vergleichbares mit, und `expand-to-fit` greift nur beim Provisionieren über rpi-sb-provisioner/IDP ([provisionmap-clear.json](image/gpt/ab_userdata/image.d/device/provisionmap-clear.json)). Das Äquivalent für das A/B-Layout ist der First-Boot-Oneshot `mp-growfs` (Layer `mp-identity`), der die letzte Partition `persistent` auf die Mediengröße zieht; Root bleibt fest (A/B-Slots). `packages:`-Listen in nur **einer** Datei der Include-Kette definieren (Listen werden positionsweise gemerged); hier gar nicht nötig, die Pins liegen im Layer.

### `config/duet-pi5.yaml`

```yaml
include:
  file: mp-base.yaml
image:
  name: mp-duet-pi5
mpnet:
  address: 10.42.0.2/24
  gateway: 10.42.0.1
  dns: 10.42.0.1
  ntp: 10.42.0.1
layer:
  net: mp-net-static
  hw: mp-duet-hw
  app: mp-dsf
```

`artefact.version` (→ Deploy-Verzeichnis, Image-Version, Release-Gate) ist lokal `0.0.0-dev.<Zeitstempel>`; CI setzt per Tag `-- IGconf_artefact_version=0.1.0-rc.1` (bzw. final `0.1.0`). Der Upstream-Default `git describe` würde im Fork Upstream-Tags liefern und das Release-Gate fälschlich auslösen.

## Layer

### `mp-suite-trixie` (Kategorie suite)
Kopie von [layer/suite/debian/trixie-minbase.yaml](layer/suite/debian/trixie-minbase.yaml) ohne `wireless-regulatory` und `iwd`:
`Requires: debian-trixie-arm64-multi, rpi-debian-trixie, rpi-misc-utils, rpi-essential-base, rpi-misc-skel, systemd-net-min, openssh-server, systemd-timesyncd`.
Nicht übernommen aus DuetPi: dnsmasq/hostapd/proftpd/telnetd/inetd (dort ohnehin deaktiviert; Angriffsfläche), `06-rpi-libs` (VideoCore-Legacy-Libs), `unattended-upgrades`/`python3-pip` (kein apt auf dem Gerät), `pmount`-USB-Automount (ggf. später), `minicom/vim/bossa-cli`, `libcamera-*` (Kamera-Ziel).

### `mp-net-static` (Kategorie connectivity)
- `VarPrefix: mpnet`; Variablen `address`, `gateway`, `dns`, `ntp` (Valid: string, Set: y).
- `Requires: systemd-net-min, systemd-timesyncd, rpi-boot-firmware`; `AfterProvider: device` (damit wir nach [layer/rpi/device/family-base.yaml](layer/rpi/device/family-base.yaml) laufen, das `01-eth0.network`/`02-wlan0.network` via `netgen` schreibt).
- customize-hooks: `01-eth0.network` mit `[Network] Address=/Gateway=/DNS=` überschreiben, `02-wlan0.network` löschen; `/etc/systemd/timesyncd.conf.d/mp.conf` mit `NTP=${IGconf_mpnet_ntp}`; an `/boot/firmware/config.txt` anhängen: `[all]`, `dtoverlay=disable-wifi`, `dtoverlay=disable-bt`. (Firmware-Pakete `firmware-brcm80211`/`bluez-firmware` bleiben, da von `rpi-device-base` verlangt; harmlos.)

### `mp-connect` (Kategorie service)
- `Requires: rpi-connect-lite, rpi-connect-ota` (Muster [examples/ota/layer/ota.yaml](examples/ota/layer/ota.yaml)). Keine eigenen Hooks; `rpi-connect-lite` legt für `meltingplot` Linger, `rpi-connect.service` und `rpi-connect-signin.path` an – Letzteres meldet das Gerät automatisch an, sobald `~/.config/com.raspberrypi.connect/auth.key` erscheint. Genau das nutzt `mp-identity` (kein Auth-Key im Build, kein per-Gerät-Build).
- Auth-Keys: Organisations-Keys (`rpoak_…`, 1–90 Tage gültig, einer je Gerät, per Dashboard oder Management-API `POST /organisation/auth-keys` mit `device_name`); persönliche Keys (`rpuak_…`) gelten nur 6 h. Für die Serie später: Geräteidentitäten (`POST /organisation/device-identities`, OTP-Public-Key, Registrierung durch rpi-sb-provisioner via `RPI_CONNECT_API_KEY`) – dann entfällt der Key ganz.

### `mp-identity` (Kategorie device) – Inbetriebnahme auf dem Gerät
- `Requires: rpi-misc-skel, device-user-admin`; `RequiresProvider: systemd` (läuft damit nach dem Skel-Layer, dessen `127.0.1.1`-Zeile in `/etc/hosts` entfernt wird). Pakete: `cloud-guest-utils` (`growpart`), `gdisk` (`sgdisk -e`), `libnss-myhostname`.
- **Identity-Datei** `/bootfs/meltingplot/identity.conf` (BOOTCONFIG-Partition, FAT, rw, vom PC beschreibbar; Vorlage `identity.conf.example`):
  ```
  printer_serial=042            # Meltingplot-Seriennummer des CHX350 (Pflicht)
  printer_name=Halle 2 links     # optional: Anzeigename in DWC/PanelDue (M550); Default "Meltingplot CHX-350 042"
  connect_authkey=rpoak_...      # optional, einmalig; wird nach Übernahme aus der Datei entfernt
  ```
- `mp-identity.service` (Type=oneshot, DefaultDependencies=no, `RequiresMountsFor=/bootfs /persistent`, After=`persistent.mount machine-id-sync.service`, Before=`mp-hostname.service`), Skript `/usr/sbin/mp-identity`:
  1. Datei vorhanden → `printer_serial` validieren (genau drei Ziffern, `^[0-9]{3}$`) und nach `/persistent/common/etc/mp-identity` (`PRINTER_SERIAL=…`, `ROLE=sbc`, optional `PRINTER_NAME=…`, druckbare Zeichen ohne `"`) sowie Hostname `meltingplot-chx-350-<serial>-sbc` nach `/persistent/common/etc/hostname` schreiben (nur wenn dort noch nichts steht; eine einmal vergebene Seriennummer lässt sich über die Datei nicht mehr ändern, da der Kunde die BOOTCONFIG-Partition beschreiben kann). `PRINTER_NAME` wird von `mp-dsf-seed` beim Anlegen von `printer-name.g` verwendet, sonst der Default mit Seriennummer.
  2. `connect_authkey` gesetzt → `install -o meltingplot -g meltingplot -m 0600` nach `/home/meltingplot/.config/com.raspberrypi.connect/auth.key`; `rpi-connect-signin.path` übernimmt die Anmeldung, sobald das Netz steht. Danach die Zeile in `identity.conf` durch `connect_authkey=<applied YYYY-MM-DD>` ersetzen (Geheimnis verlässt die FAT-Partition).
  3. Ohne Datei: nichts tun (Fallback-Hostname `meltingplot-unprovisioned-<Pi-Serial>-sbc` aus `mp-hostname`, damit ein nicht in Betrieb genommenes Gerät sofort erkennbar ist).
- `mp-hostname.service` (Before=`network-pre.target systemd-hostnamed.service`, After=`mp-identity.service`), Skript `/usr/sbin/mp-hostname`: Hostname-Quelle in dieser Reihenfolge: (1) `M550 P"…"` aus `/persistent/shared/opt/dsf/sd/sys/meltingplot/printer-name.g` (Kundenname, s. `mp-dsf`), (2) `PRINTER_NAME` bzw. Default `meltingplot-chx-350-<serial>-sbc` aus `/persistent/common/etc/mp-identity`, (3) `meltingplot-unprovisioned-<letzte 6 Zeichen aus /proc/device-tree/serial-number>-sbc`. Ableitung: Nicht-Alphanumerisches → `-`, zusammenfassen, trimmen, ≤ 63 Zeichen; setzt den Kernel-Hostname (`hostname`). `/persistent/common/etc/hostname` dient nur noch als Cache des zuletzt gesetzten Werts. Schema-Default: `meltingplot-chx-350-<serial>-<rolle>` mit Rolle `sbc` (Duet-Pi) bzw. `hmi`. `/etc/hosts` ist read-only und bekommt im Image keinen `127.0.1.1`-Eintrag (der `rpi-misc-skel`-Eintrag mit dem Build-Hostnamen wird entfernt); die Auflösung des eigenen Namens übernimmt `libnss-myhostname` (`myhostname` in `/etc/nsswitch.conf`). Vorbild: `machine-id-sync.service` in [image.d/postbuild.overlay/](image/gpt/ab_userdata/image.d/postbuild.overlay/). Ergebnis: **ein Image und ein OTA-Bundle für alle Drucker**; Hostname = DWC-Anzeigename = Kundenname (DCS erzwingt die Übereinstimmung, s. `mp-dsf`), Meltingplot-Identität über Seriennummer in `mp-identity` und Connect-Tags.
- `mp-growfs.service` (Type=oneshot, After=`persistent.mount`, `ConditionPathExists=!/persistent/common/.growfs-done`), Skript `/usr/sbin/mp-growfs`: Boot-Disk aus `/dev/disk/by-slot/persistent` ableiten, `sgdisk -e <disk>` (Backup-GPT ans Medienende), `growpart <disk> <partnr>`, `resize2fs /dev/disk/by-slot/persistent` (online), Marker schreiben. Nötig, weil beim Flashen per Imager/dd kein `expand-to-fit` greift (nur rpi-sb-provisioner/IDP). Auf NVMe identisch.

### `mp-duet-hw` (Kategorie hw)
- `Requires: rpi-boot-firmware`; `RequiresProvider: hw:device:rpi:pi5`. Paket `gpiod` (Diagnose).
- customize-hook: `sed -i 's/^#dtparam=spi=on/dtparam=spi=on/' $1/boot/firmware/config.txt` (Pi5: SPI0 am RP1 → `/dev/spidev0.0`).
- Overlay: `/etc/sysctl.d/10-panic.conf` (`kernel.panic=1`). Den spidev-Puffer setzt `spidev.bufsiz=8192` in der Kernel-Kommandozeile; eine Datei in `/etc/modprobe.d` (wie bei DuetPi) erreicht die dracut-Initramfs nicht, die spidev schon lädt (rc.85).
- customize-hook: `lsm=apparmor` in `/boot/firmware/cmdline.txt` einfügen (vor `rootwait`; der Slot-Postprocess schreibt nur `root=` um) – Voraussetzung für die Plugin-Sperre in `mp-dsf`. `cgroup_enable=memory` aus DuetPi wird nicht übernommen.

### `mp-dsf` (Kategorie app)
- `Requires: mp-duet-hw, device-user-admin, rpi-debian-trixie, sys-build-base`; `RequiresProvider: systemd`; `VarRequires: IGconf_sys_apt_keydir, IGconf_device_user1`.
- `VarPrefix: dsf`; Variablen `assetdir: ${DIRECTORY}/${STEM}.d` (Valid: dir; Muster [device/pi5/device.yaml](device/pi5/device.yaml)), `version: 3.7.0~rc.1`, `suite: unstable` (Valid: `stable,unstable`), `uid: 992` (int:100-999), `config_dir: ${@SRCROOT}/chx350-config` (Valid: dir; Checkout von `Meltingplot/chx350-config`, als Submodule gepinnt → reproduzierbar ohne Netzzugriff im Build; der Commit landet in der Manifest-/SBOM-Ausgabe). Die Sources-Datei wird aus `apt/duet3d.sources.in` mit `Suites: ${IGconf_dsf_suite}` gerendert (setup-hook, `envsubst`), damit der Wechsel auf `stable` beim 3.7.0-Final eine Config-Zeile ist.
- `mirrors: [ ${IGconf_dsf_assetdir}/apt/duet3d.sources ]`; setup-hook installiert `duet3d.gpg` nach `$1/usr/share/keyrings/` **und** `$IGconf_sys_apt_keydir` (Muster [layer/app-container/docker/engine-trixie.yaml](layer/app-container/docker/engine-trixie.yaml); `cleanup10-deb822-signedby` setzt `Signed-By`). Sources-Datei:
  ```
  X-IG-Signed-By: /usr/share/keyrings/duet3d.gpg
  Types: deb
  URIs: https://pkg.duet3d.com/
  Suites: unstable          # ${IGconf_dsf_suite}; RC-Pakete liegen nur hier
  Components: armv7
  Architectures: arm64
  ```
- essential-hook: `groupadd -g 986 dsf; useradd -r -u 992 -g dsf -d /opt/dsf -s /usr/sbin/nologin dsf`.
- Pakete gepinnt über `${IGconf_dsf_version}`: `duetsoftwareframework`, `duetcontrolserver`, `duetwebserver`, `duetwebcontrol`, `duettools`, `duetruntime`, `duetpluginservice` (=3.7.0~rc.1), `duetsd=1.1.0`, `reprapfirmware` (apt löst `3.7.0~rc.1-N` über die exakte Abhängigkeit von `duetsoftwareframework`), `avahi-daemon`, `apparmor`, `python3`, `python3-venv` (für Vigil).
- Weitere Variablen: `vigil_version: 1.3.0-beta.1` (Required), `vigil_sha256: acc7e7c16dd851474d4157188e365309de76246de1245ff04144832ea42cca32` (Required; Asset `Vigil-1.3.0-beta.1-dwc37.zip`, 300 147 Bytes, Pre-Release vom 2026-09-10), `dsf_python_version: 3.7.0b1` (Required). **Versionspinning gilt auch für das Plugin:** Der Layer lädt ausschließlich das offizielle Release- oder Pre-Release-Asset `https://github.com/Meltingplot/dwc-vigil/releases/download/v${vigil_version}/Vigil-${vigil_version}-dwc${MAJOR}${MINOR}.zip`, wobei `MAJOR.MINOR` aus `dsf_version` abgeleitet wird (3.7.0~rc.1 → `dwc37`). Liefert der Download 404 (kein Release für diese DSF/DWC-Generation) oder stimmt die sha256 nicht, **bricht der Build mit einer klaren Fehlermeldung ab** („Vigil ${vigil_version} hat kein Release-Asset für DWC ${MAJOR}.${MINOR}“). Keine lokal gebauten oder unveröffentlichten Artefakte. Gleiche Regel für `dsf-python`: exakte Version aus PyPI (aktuell nur `3.7.0b1` verfügbar), Fehler bei Nichtverfügbarkeit.
- **Release-Gate (Pre-Release-Regel):** Pre-Releases (Duet-Suite `unstable`/`~rc`, Vigil `-rc.`/`-dev`, PyPI `b`/`rc`) sind zulässig, solange das Image selbst Dev-/RC-Stand ist, d.h. `artefact.version` einen Vorab-Suffix trägt (`0.1.0-rc.1`, `0.1.0-dev.20260910`). Trägt `artefact.version` keinen Suffix (finales Release), prüft ein Hook (`prebuild05-mp-release-gate` im Quellbaum) alle Pins: `dsf_suite` muss `stable` und `dsf_version` ohne `~` sein, `vigil_version` ohne `-rc`/`-dev`/`-beta`, `dsf_python_version` ohne `a`/`b`/`rc`, chx350-config-Commit auf einem Release-Tag – sonst Abbruch mit Auflistung der verletzenden Pins. Damit kann der Durchstich sofort mit `3.7.0~rc.1` + Vigil `1.3.0-beta.1` + `dsf-python 3.7.0b1` laufen, ein finales Kundenrelease aber nie versehentlich Vorabversionen enthalten.
- Konsistenzprüfung chx350-config: der Submodule-Commit muss auf dem Branch `${MAJOR}.${MINOR}` (z.B. `3.7`) liegen (`git branch -r --contains HEAD`), sonst Build-Abbruch. Zusätzlich `/etc/apt/preferences.d/duet3d` mit `Pin: version 3.7.0~rc.1*` Priority 1001 für die DSF-Pakete, damit `unstable` nie eine neuere Beta/RC hineinzieht. **Kein** `duetpimanagementplugin`.
- customize-hooks:
  1. `enable-units duetcontrolserver duetwebserver duetpluginservice duetpluginservice-root mp-dsf-seed avahi-daemon apparmor`; `adduser dsf video`; Assert `id -u dsf` == 992.
  2. **Persistenz / Drucker-Konfiguration:** vom Paket `duetsd` gelieferte Platzhalter (`/opt/dsf/sd/sys/config.g` u.ä.) entfernen. Dann `sys/`, `macros/`, `filaments/` aus `${IGconf_dsf_config_dir}` nach `/opt/dsf/sd/` kopieren (ohne `.git`, `CLAUDE.md`, `LICENSE`, `.gitignore`) – diese Dateien sind **image-owned**: sie werden bei jedem Boot in den Shared-Pfad gepusht, Nutzeränderungen halten also nur bis zum nächsten Boot, OTA liefert neue Stände. Alle Pfade aus `protected.list` anschließend aus `/opt/dsf/sd/` nach `/usr/share/meltingplot/dsf-skel/sd/` **verschieben** (so liegen sie nicht im Image-Pfad und werden nicht gepusht). `protected.list` (initial, deckungsgleich mit der Schutzliste von `dwc-meltingplot-config` plus Druckername): `sys/config-override.g`, `sys/meltingplot/machine-override`, `sys/meltingplot/dsf-config-override.g`, `sys/meltingplot/global-override.g`, `sys/meltingplot/printer-name.g`, `filaments/*/config-override.g`, `filaments/*/temps.g`. `/opt/dsf/sd/{gcodes,menu}` und `/opt/dsf/plugins` leer anlegen; alles `dsf:dsf`, Verzeichnisse 2770, Dateien 0660 (passt zu DSF `UMask=0002`). `/opt/dsf/sd/firmware` (aus `reprapfirmware`) und `/opt/dsf/bin` bleiben immutable im Image, je Slot. Hinweis: in `dsf-config-override.g` bleibt `M552/M554` auskommentiert, die IP kommt von systemd-networkd; die `M550`-Zeile wandert nach `printer-name.g` (s. Kundenspezifischer Druckername).
  2b. **DWC-Verzeichnis:** `/opt/dsf/sd/www` als echtes Verzeichnis anlegen (falls das Paket dort einen Symlink auf `/opt/dsf/dwc` setzt, diesen ersetzen) und den Inhalt von `/opt/dsf/dwc` hineinkopieren; `/opt/dsf/dwc` durch einen Symlink auf `/opt/dsf/sd/www` ersetzen (spart ~35 MB, Fallback-Pfad bleibt gültig). `www` wird slot-shared (s.u.): `rpi-persistent-shared-init` pusht bei jedem Boot die DWC-Dateien des aktiven Slots per Checksum nach `/persistent/shared/opt/dsf/sd/www` – gewollt, damit OTA und Rollback jeweils ihre DWC-Version ausliefern; von Plugins hinzugefügte Dateien liegen nicht im Image und bleiben erhalten (kein `--delete`).
  2c. **Vigil vorinstallieren** (Nachbau der DSF-Installationslogik im Chroot, da DCS beim Bauen nicht läuft): Release-Zip laden (s. Versionspinning, Abbruch bei fehlendem Asset), sha256 prüfen, `plugin.json` im Zip gegen `vigil_version` (`"version": "1.3.0-beta.1"`) und `dwcVersion`/`sbcDsfVersion` (`"3.7"`) gegen die DSF-Generation prüfen, entpacken. Zip-Layout (verifiziert): `plugin.json`, `dsf/<dsfFiles>` (flach, kein Architektur-Unterordner, reines Python), `dwc/js/*.js(.map)`, `dwc/css/*.css` (Liste in `dwcFiles`), `rrfFiles: []`. `plugin.json` → `/usr/share/meltingplot/dsf-skel/plugins/Vigil.json`; `dsf/*` → `.../plugins/Vigil/dsf/` (`vigil-daemon.py` 0770); die in `dwcFiles` gelisteten Dateien → `/opt/dsf/sd/www/<pfad>` (image-owned, wird gepusht); venv am **endgültigen Pfad** `/opt/dsf/plugins/Vigil/venv` anlegen (`python3 -m venv`, `pip install dsf-python==${dsf_python_version}`; venv enthält absolute Pfade), danach nach `.../dsf-skel/plugins/Vigil/venv` verschieben; alles `dsf:dsf`. `mp-dsf-seed` installiert bzw. **aktualisiert** das Plugin auf `/opt/dsf/plugins/`, wenn dort kein `Vigil.json` liegt oder dessen `version` vom Skelett abweicht (Plugin-Dateien werden bewusst nicht jeden Boot gepusht, weil DSF im Manifest `data` schreibt). Autostart: `plugins.txt` im Skelett enthält `Vigil`. DWC-Seite: `enabledPlugins: ["Vigil"]` in einer geseedeten `sd/sys/dwc-settings.json` (prüfen, ob DWC 3.7 die Liste dort erwartet). Vigil-Daten: `/opt/dsf/sd/Vigil` wird slot-shared, liegt nicht im Image → Betriebsstundenzähler überleben OTA und Rollback.
  3. `config.json` (DCS, gehört uns): `PluginSupport: true`, `RootPluginSupport: false`, `DisablePluginInstallations: false`; `GpioChipDevice`/`TransferReadyPin 25`/`SpiDevice /dev/spidev0.0` Default belassen, auf Hardware prüfen. `plugins.json` (DuetPluginService, gehört uns): `DisableAppArmor: true` (DSF könnte seine Per-Plugin-Profile nicht nach `/etc/apparmor.d` schreiben), `PreinstallPackageCommand`/`InstallPackageCommand`/`InstallLocalPackageCommand`/`InstallPythonPackageCommand` auf `/bin/false` (Plugins mit Paketabhängigkeiten scheitern bei der Installation).
- **Plugin-Policy** (User-Vorgabe: nachträglich nur reine DWC-Plugins; von Meltingplot ausgelieferte SBC-Plugins wie Vigil laufen): DSF kennt keinen DWC-only-Modus; jede Installation läuft über DuetPluginService (dsf- und root-Instanz), DWC-Dateien werden nach `/opt/dsf/sd/www` kopiert, SBC-Dateien nach `/opt/dsf/plugins/<id>/dsf`; Python-Plugins startet die dsf-Instanz via `/bin/bash -c "<plugindir>/venv/bin/python <exe>"`. Da AppArmor weder Bash- noch Python-Argumente filtern kann, wird über **Leserechte** eingeschränkt. Umsetzung:
  - **AppArmor-Profilkette** in `/etc/apparmor.d/opt.dsf.bin.DuetPluginService` (enforce, gilt für beide Instanzen, da gleiches Binary): (1) `DuetPluginService`: Lesen `/opt/dsf/**`, `/usr/lib/**`, `/etc/**`; Schreiben `/opt/dsf/plugins/**`, `/opt/dsf/sd/**`, `/opt/dsf/conf/plugins.txt`; Unix-Socket `/run/dsf/**`; einzige `x`-Regel: `/bin/bash ix -> &DuetPluginService//dsf_launcher` (gestapelt, nicht gewechselt: unter `NoNewPrivileges` erlaubt der Kernel nur Übergänge, bei denen das alte Profil Teil des neuen Labels bleibt; ein `Cx` wird mit `info="no new privs"` verweigert). (2) Kindprofil `dsf_launcher` (bash): einzige `x`-Regel `/usr/bin/python3* Px -> DuetPluginService//dsf_plugin_py` (voller Name, da Geschwisterprofil; das Elternprofil bleibt über seine eigene `ix`-Regel im Stapel), sonst nichts. (3) Kindprofil `dsf_plugin_py`: Lesen nur `/usr/lib/python3*/**`, `/opt/dsf/plugins/Vigil/**` (pro freigegebenem Plugin ein Eintrag, aus dem Layer generiert), rw `/opt/dsf/sd/Vigil/**`, Socket `/run/dsf/dcs.sock`, r `/proc/**`, `/sys/class/thermal/**`, `/sys/class/hwmon/**` (Vitals), **keine `x`-Regel**, `deny /opt/dsf/plugins/** r` für alles Übrige. Ergebnis: Vigil läuft; ein nachträglich installiertes SBC-Plugin kann sein eigenes Skript nicht lesen bzw. sein Binary nicht ausführen und startet nie (Denial in `journalctl -k`); DWC-only-Plugins funktionieren. Voraussetzung: `lsm=apparmor` (mp-duet-hw) und `apparmor.service` (lädt die Profile aus dem Image). **Ergänzt (2026-09-28, Befund):** Die Leseregel gilt per Pfad, der Code unter `/opt/dsf/plugins/<id>` lag aber beschreibbar auf der Persistenzpartition (`dsf:dsf`, 2770): `meltingplot` (damals in `dsf`) konnte Vigils Code ändern, und ein in DWC hochgeladenes Plugin mit gleicher Id ersetzt den Code per Upgrade (DSF `InstallPlugin`: erst Deinstallation, dann Installation), beides lief danach im Profil des gebündelten Plugins. Seitdem hängt `mp-dsf-seed` nach dem Seeden die Kopie aus `dsf-skel` (EROFS) read-only per Bind-Mount über `/opt/dsf/plugins/<id>`; ein Upload gleicher Id scheitert am Code (Manifest gelöscht, beim nächsten Boot wiederhergestellt). Die Kopie darunter bleibt für einen Slot ohne Mount (Rollback), das Profil bleibt unverändert. **Entscheidung (User, 2026-09-28):** Nachladen von Plugins (QA-Sideload) nur auf Beta-/RC-Images, nie auf einem finalen. Umsetzung: `mp-apparmor-lock.service` setzt auf finalen Images (Version ohne Suffix) nach `apparmor.service` `/sys/module/apparmor/parameters/lock_policy` = 1; bis zum nächsten Boot lässt der Kernel kein Profil mehr laden, ersetzen oder entfernen, auch nicht für root, und setzt das Flag nicht zurück. Grenze: root kann weiterhin die Read-only-Mounts lösen oder Code außerhalb des Plugin-Dienstes starten; auf finalen Images begrenzt das nur, wer einen Administrator-Key hat.
  - **systemd-Härtung** als zweite Schicht per Drop-in für `duetpluginservice.service` und `duetpluginservice-root.service`: `NoNewPrivileges=yes`, `ProtectSystem=strict`, `ReadWritePaths=/opt/dsf/plugins /opt/dsf/sd /opt/dsf/conf`, `NoExecPaths=/opt/dsf/sd /persistent /home /tmp /var` (nicht `/opt/dsf/plugins`, dort liegt Vigils venv-Python-Symlink).
  - Fallback, falls der DSF-Installationspfad auf dem Immutable Root nicht sauber läuft: `DisablePluginInstallations: true`; Vigil und gewünschte DWC-Plugins kommen dann ausschließlich per OTA ins Image.
- Overlay:
  - `slot-shared.d/dsf.conf`: `Version=1` + `Path=/opt/dsf/sd/sys`, `/opt/dsf/sd/gcodes`, `/opt/dsf/sd/macros`, `/opt/dsf/sd/filaments`, `/opt/dsf/sd/menu`, `/opt/dsf/sd/www`, `/opt/dsf/sd/Vigil`, `/opt/dsf/plugins`, `/opt/dsf/conf` (bewusst nicht `firmware`, damit ein Rollback die zum Slot passende Firmware flasht). Im Image liegende Dateien unter shared Pfaden sind ausschließlich solche, die wir besitzen und die bei jedem Boot gepusht werden sollen: `conf/config.json`, `conf/plugins.json`, `sd/www/**` (DWC), `sd/{sys,macros,filaments}/**` aus chx350-config abzüglich `protected.list`. Geschützte und maschinenlokal erzeugte Dateien liegen nicht im Image und bleiben Nutzerzustand. Da der Push kein `--delete` macht, bleiben aus dem Repo entfernte Dateien auf dem Gerät liegen – bei Bedarf eine `obsolete.list` im Layer pflegen, die `mp-dsf-seed` löscht.
  - `mp-dsf-seed.service` (Type=oneshot, After=`local-fs.target persistent-shared-init.service mp-identity.service mp-hostname.service`, Before=`duetcontrolserver.service duetwebserver.service duetpluginservice.service`, WantedBy=`sysinit.target`, da DCS an `sysinit.target` hängt): `/usr/sbin/mp-dsf-seed` = `cp -an /usr/share/meltingplot/dsf-skel/sd/. /opt/dsf/sd/` und `cp -an .../conf/. /opt/dsf/conf/` (no-clobber) + `chown -R dsf:dsf`. Zusätzlich: fehlt `sys/meltingplot/printer-name.g`, wird es mit `M550 P"<PRINTER_NAME aus mp-identity, sonst meltingplot-chx-350-<serial>-sbc>"` angelegt – das ist der **Anzeigename** (Objektmodell `network.name`, DWC-Titelzeile, PanelDue) und zugleich die Quelle des Linux-Hostnamens (s. Kopplung unten). Da `mp-dsf-seed` nach `mp-hostname` läuft, setzt `mp-hostname` beim allerersten Boot den Hostnamen direkt aus `mp-identity` (`PRINTER_NAME` bzw. Default) – dieselbe Ableitung, damit Hostname und `M550` schon beim ersten Start übereinstimmen. Ersetzt DuetPis `replace-dsf-configs` und den Git-Sync des `MeltingplotConfig`-Plugins, überschreibt nie.
  - **Kundenspezifischer Druckername – Kopplung an den Hostnamen:** DCS prüft bei `M550`, dass Buchstaben und Ziffern des Namens mit dem Linux-Hostnamen übereinstimmen (`Environment.MachineName`, Fehler „Machine name must consist of the same letters and digits as configured by the Linux hostname“); DCS setzt den Hostnamen nicht selbst. Der DWC-Anzeigename ist deshalb immer der Hostname bis auf Satzzeichen/Leerzeichen. Konsequenz: `printer-name.g` (geschützt, überlebt OTA/Rollback) ist die **einzige Quelle** für beides. `mp-hostname` liest beim Boot aus dem persistenten Pfad `/persistent/shared/opt/dsf/sd/sys/meltingplot/printer-name.g` den `M550 P"…"`-Wert, leitet den Hostnamen ab (Nicht-Alphanumerisches → `-`, Mehrfach-`-` zusammenfassen, Ränder trimmen, Kleinschreibung – der DCS-Vergleich ist `CurrentCultureIgnoreCase` –, ≥ 1 Buchstabe/Ziffer; DCS begrenzt den `M550`-Namen auf 40 Zeichen, das Makro validiert ASCII-Buchstaben/Ziffern/Leerzeichen/`-` und ≤ 40 Zeichen) und setzt ihn; anschließend führt RRF `M550` mit dem Originaltext aus, der die DCS-Prüfung besteht. Fehlt die Datei, gilt der Default `M550 P"meltingplot-chx-350-<serial>-sbc"` (identisch zum Hostnamen-Schema). Drei Wege, den Namen zu setzen: (a) bei der Inbetriebnahme über `printer_name=` in `identity.conf`, (b) der Kunde bearbeitet die Datei in DWC (System → `sys/meltingplot/printer-name.g`; wirksam nach Reboot, bis dahin meldet `M550` den Fehler – das Makro vermeidet das), (c) Makro `macros/meltingplot/maintenance/set-printer-name` (M291-Texteingabe, schreibt die Datei per `echo >`, meldet „Neustart erforderlich“ und bietet `M999`/Reboot an). Ein Kunde mit zehn Druckern sieht damit in DWC, Browser-Tab und PanelDue seine eigenen Namen. Entscheidung (User): Der SBC sitzt nicht kundenseitig im Netz (eigenes VLAN hinter dem HMI), sein Hostname ist für den Kunden reine DWC-Anzeige und daher **frei wählbar**; der Hostname ist **nicht** mehr die Meltingplot-Identität; die Seriennummer steht in `/persistent/common/etc/mp-identity`, in `release.json`-/Vigil-Auswertungen und in Raspberry Pi Connect als Tag/Beschreibung (`chx-350-<serial>`, bei der Registrierung per API oder im Dashboard gesetzt). Der **Connect-Gerätename bleibt fest** `meltingplot-chx-350-<serial>-sbc` bzw. `-hmi`: er wird beim Anlegen des Auth-Keys bzw. der Geräteidentität als `device_name` gesetzt (plus Tag `chx-350-<serial>`) und folgt späteren Hostnamen-Änderungen nicht. Support-Weg per SSH als `mpadmin` (seit 2026-09-28 nicht mehr über die Connect-Shell, die keine Rechte hat): `sudo mp-set-printer-name "Halle 2 links"` (Skript in `mp-identity`, schreibt `printer-name.g` in den persistenten Pfad, setzt den Hostnamen sofort transient und weist auf den nötigen DCS-Neustart hin). Ein direktes `hostnamectl set-hostname` funktioniert nicht, weil `/etc/hostname` auf dem Read-only-Root liegt; `hostnamectl --transient` wäre nur bis zum Reboot wirksam. Voraussetzung in `chx350-config` (Branch 3.7, kleine Änderung): `dsf-config.g` ruft nach `dsf-config-override.g` per `if fileexists(...)`/`M98` die Datei `printer-name.g` auf, und `dsf-config-override.g` verliert die `M550`-Zeile mit dem `xxx`-Platzhalter. Der Linux-Hostname, der Connect-Gerätename und `<hostname>.local` bleiben davon unberührt (Flottenidentität); in Connect kann Meltingplot bei Bedarf zusätzlich den Anzeigenamen des Geräts pflegen.
  - `duetcontrolserver.service.d/mp.conf`: `[Unit] After=mp-dsf-seed.service opt-dsf-sd-sys.mount opt-dsf-conf.mount` (DCS hat upstream kein `After=`).
  - `/etc/avahi/services/duet3.service` (aus DuetPi `02-mdns`).
- `hooks/postbuild50-dsf-assert`: Build bricht ab, wenn unter einem shared Pfad reguläre Dateien außer `conf/config.json`, `conf/plugins.json`, `sd/www/**` und den chx350-config-Dateien liegen (insbesondere nichts unter `/opt/dsf/plugins`), eine Datei aus `protected.list` noch unter `/opt/dsf/sd` liegt, `/opt/dsf/sd/sys/config.g`, `/opt/dsf/sd/www/index.html` oder `dsf-skel/plugins/Vigil.json` fehlt, `dsf-skel/plugins/Vigil/venv/bin/python` nicht auf `/usr/bin/python3*` zeigt, `dsf`-UID ≠ 992, `dtparam=spi=on` oder `lsm=apparmor` fehlt, oder das AppArmor-Profil eine `x`-Regel enthält.
- Konsequenzen (dokumentieren): Firmware-Upload per DWC funktioniert nicht (`/opt/dsf/sd/firmware` liegt im EROFS); `M997` bzw. `DuetControlServer -u` flashen aus genau diesem Verzeichnis und sind der Weg, den `mp-dsf-firmware` nutzt. Updates kommen als OTA-Bundle. Nachträglich installierte SBC-Plugins werden nie ausgeführt, DWC-Plugins und das mitgelieferte Vigil funktionieren. DWC-Settings, Heightmaps etc. liegen unter `sd/sys` → persistent.
- **DWC-Warnung „Laufwerk fast voll“ (Befund 2026-09-11, Laborlauf):** DWC prüft bei jedem Verbindungsaufbau nur `volumes[0]` (App.vue in DWC 3.7: Kapazität > 256 MiB und < 5 % frei → Warnung, keine Einstellung dagegen). DCS listet alle Mounts in Mount-Reihenfolge (`DriveInfo.GetDrives`, `GatherVolumeData` in `PeriodicUpdateService.cs`, kein Filter), `volumes[0]` ist deshalb immer `/` – hier das EROFS-Root mit 361 MiB und prinzipbedingt 0 Byte frei. Uploads gehen nach `0:/gcodes` → `/persistent`, die Warnung ist also falsch, aber verunsichert Kunden. Entscheidung (User): unterdrücken. Umsetzung in `mp-dsf-configure` nach dem Kopieren nach `sd/www`: die eine Bedingung im minifizierten Bundle `js/app-*.js` bekommt `a.path!==\`/\`&&` vorangestellt (Root-Volume überspringen), der Precache-Eintrag der Datei in `service-worker.js` bekommt die neue MD5, damit Browser mit gecachtem Bundle die neue Datei laden. Der Patch ist an DSF-Version **und** SHA-256 des Original-Bundles gebunden (`case $DSF_VERSION` im Skript); jede andere DWC-Version bricht den Build ab, bis der Patch geprüft und die neue Prüfsumme eingetragen ist. Upstream-Weg: DCS will laut eigenem Kommentar, dass Volume 0 die virtuelle SD-Karte ist – Issue/PR an Duet3D (DCS sortiert das Volume mit dem gcodes-Verzeichnis nach vorn oder überspringt ein Read-only-Root; alternativ prüft DWC das Volume, das `directories.gCodes` trägt). Sobald das in einer gepinnten Version enthalten ist, entfällt der Block. Das Versuchs-Pi zeigt die Warnung bis zum nächsten OTA-Release weiter. **Erledigt (2026-09-24):** Das Image nimmt DWC jetzt aus dem Fork `Meltingplot/DuetWebControl`, als Paket `duetwebcontrol` des eigenen DSF-Builds (`packages.list`); dessen Commit 13e0b5b4 prüft für die Warnung die Mounts unter `/opt/dsf/sd` statt `volumes[0]`. Der Bundle-Patch in `mp-dsf-configure` ist entfernt.

## Inbetriebnahme eines Druckers (Phase 1: SD/NVMe per Imager)

Befund: Connect-Deployments und Auth-Keys sind pro Gerät; beim IDP-Provisioning über rpi-sb-provisioner gibt es keine Hooks, die in Partitionen schreiben (`bootfs-mounted`/`rootfs-mounted` existieren dort nicht, nur `post-flash` auf dem Host mit Serial/MAC/Image-SHA). Deshalb trägt die BOOTCONFIG-Partition (`/bootfs`, 32 MB FAT, rw, enthält sonst nur `autoboot.txt`) die gerätespezifischen Daten, und der erste Boot übernimmt sie (Layer `mp-identity`).

Ablauf (README-Kapitel „Inbetriebnahme“):
1. Release-Asset `mp-duet-pi5-<ver>.img.zst` laden, SHA256 gegen `SHA256SUMS` prüfen.
2. Auf SD oder NVMe (USB-Adapter) schreiben: Raspberry Pi Imager („Use custom“, `.zst`-Support prüfen) oder `zstdcat … | sudo dd of=/dev/sdX bs=4M conv=fsync`. Keine Imager-OS-Anpassungen verwenden (zielen auf RPi-OS-`firstrun.sh`, hier wirkungslos).
3. Erste Partition `BOOTCONFIG` mounten, `meltingplot/identity.conf` aus der Vorlage anlegen: `printer_serial`, optional `printer_name` (Kundenwunsch, wird DWC-Name und Hostname), optional `connect_authkey` (Organisations-Key aus dem Connect-Dashboard bzw. `POST /organisation/auth-keys` mit `device_name=meltingplot-chx-350-<serial>-sbc` und `tags: ["chx-350-<serial>", "sbc"]`, `ttl_days` kurz). Die Seriennummer als Connect-Tag ist die Flottenidentität, unabhängig vom späteren Hostnamen.
4. Medium in den Pi5 am Duet, Duet-Board und HMI-Netz (10.42.0.1) verbunden, einschalten. Erster Boot: `machine-id-sync` → `mp-identity` (Hostname, Auth-Key) → `mp-hostname` → `mp-growfs` → `persistent-shared-init` → `mp-dsf-seed` (Vigil, `M550` mit Serial) → DCS. Anmeldung bei Connect erfolgt automatisch, das Gerät erscheint als `meltingplot-chx-350-<serial>-sbc`.
5. Abnahme: DWC unter `http://10.42.0.2/`, `M115`/`M122`, Connect-Remote-Shell, Vigil-Dashboard; Ergebnis im Inbetriebnahmeprotokoll (Serial, Pi-Serial, Image-Version, Datum) festhalten.

Rollen: die Rolle ist im Image fest (`sbc` im Duet-Image, `hmi` im HMI-Image), die Identity-Datei ist für beide gleich (nur `printer_serial`, optional `connect_authkey`); Hostname `meltingplot-chx-350-<serial>-hmi` beim HMI.
Später (Phase 1b, Secure Boot): rpi-sb-provisioner (`RPI_DEVICE_FAMILY=5`, `RPI_DEVICE_STORAGE_TYPE=sd|nvme`, IDP-Archiv als `GOLD_MASTER_OS_FILE`, `RPI_CONNECT_API_KEY` für die automatische Geräteidentität) ersetzt Schritte 2–3; `expand-to-fit` übernimmt die Vergrößerung, `mp-growfs` erkennt das (Marker) und tut nichts. Die Identity-Datei kann dann im `post-flash`-Hook nicht mehr geschrieben werden → `printer_serial` entweder über `RPI_CONNECT_DESCRIPTION`/`device_name` in Connect pflegen oder die Datei nachträglich per Connect-Shell anlegen (vor dem ersten Boot mit Identität, da eine vergebene Seriennummer nicht überschrieben wird).

## OTA-Prozess und Release-Pipeline

### Versionierung und Artefakte
- Quelle der Wahrheit: Git-Tag `duet-pi5/v<X.Y.Z>` im öffentlichen Fork; CI setzt `IGconf_artefact_version=<X.Y.Z>` und `SOURCE_DATE_EPOCH` = Commit-Zeit des Tags. `image.name` bleibt `mp-duet-pi5`; Dateien werden beim Release mit Version umbenannt.
- Deploy-Verzeichnis (`work/deploy-<ver>/`, aus [layer/base/deploy-base.d/hooks/](layer/base/deploy-base.d/hooks/) und [image.d/hooks/deploy05-update](image/gpt/ab_userdata/image.d/hooks/deploy05-update)): `mp-duet-pi5.img.zst`, `mp-duet-pi5.update.tar.zst` (Bundle: tar mit `boot` + `system` als Android-Sparse, ohne Manifest/Signatur), `mp-duet-pi5.idp.tar.zst`, `filesystem-<ver>.sbom.zst` (SPDX-JSON, syft), `manifest.zst` (Paketliste), `config.yaml.zst`, `deployed.json` (nur SHA-1).
- Eigener Deploy-Hook `meltingplot/hooks/deploy20-mp-release` (Quellbaum-Hooks laufen nach den Layer-Hooks, vor `deploy99-manifest`): schreibt `release.json` mit Version, Image-Name, Commit des Forks, Commit des chx350-config-Submodules, DSF/RRF/DWC-Versionen (aus `manifest`), Vigil- und dsf-python-Version, `SOURCE_DATE_EPOCH`, sowie `SHA256SUMS` über alle Artefakte. Optional `SHA256SUMS.minisig` (minisign, Schlüssel als GitHub-Secret) als Herkunftsnachweis – Connect selbst prüft nur SHA-256.
- Release-Assets (alle < 2 GiB): `mp-duet-pi5-<ver>.update.tar.zst`, `-<ver>.img.zst`, `-<ver>.idp.tar.zst`, `-<ver>.sbom.spdx.json.zst`, `-<ver>.manifest.zst`, `release.json`, `deployed.json`, `SHA256SUMS(.minisig)`. Release-Notes aus `RELEASE.md`/Tag-Message mit Änderungen an DSF-Version und chx350-config.

### CI (`.github/workflows/meltingplot-duet-pi5.yml`)
- Trigger: Push auf `meltingplot`-Branch und PRs (voller Build ohne Release, damit fehlende Release-Assets oder Pin-Fehler früh auffallen), Tag `duet-pi5/v*` (Build + Release; Tags mit Vorab-Suffix erzeugen ein GitHub-Pre-Release), `workflow_dispatch`.
- Runner `ubuntu-24.04-arm` (wie [.github/workflows/build.yml](.github/workflows/build.yml); für öffentliche Repos kostenlos). Schritte: `actions/checkout` mit `submodules: recursive`; `sudo chmod o+x /home/runner`; `sudo ./install_deps.sh`; `./test/run-all.sh` (Metadaten-/Layer-Lint) ; `actions/cache` für `meltingplot/.cache/apt` (Key: Hash der Layer-Dateien + Datum) und `work/<gnutype>` (Host-Tools inkl. syft); Build:
  ```
  SOURCE_DATE_EPOCH=$(git log -1 --format=%ct) ./rpi-image-gen build -S ./meltingplot -c duet-pi5.yaml -B "$RUNNER_TEMP/work" \
    -- IGconf_artefact_version="$VER" IGconf_sys_apt_cachedir="$PWD/meltingplot/.cache/apt"
  ```
  Danach Artefakte umbenennen, `SHA256SUMS` prüfen, bei Tag `gh release create duet-pi5/v$VER --verify-tag --notes-file …` mit allen Assets; auf Branch/PR nur `actions/upload-artifact` (Retention 14 Tage).
- Keine Secrets im Build nötig (SSH-Public-Keys sind committet); optional `MINISIGN_KEY` für die Signatur. Concurrency-Gruppe pro Ref, Timeout 120 min.
- Reproduzierbarkeit: Pins (DSF, Vigil, dsf-python, Submodule) + `SOURCE_DATE_EPOCH` + Debian-Mirror nicht gepinnt → Debian-Pakete können zwischen zwei Builds derselben Version abweichen; für Auditzwecke ist die SBOM des jeweiligen Builds maßgeblich. Härtere Reproduzierbarkeit später über `debian-trixie-arm64-minbase-snapshot` (snapshot.debian.org).

### Rollout über Raspberry Pi Connect (Organisations-Account)
1. Artefakt registrieren (Dashboard → Remote update): Name `mp-duet-pi5 <ver>` (muss eindeutig sein), URI `https://github.com/Meltingplot/rpi-image-gen/releases/download/duet-pi5%2Fv<ver>/mp-duet-pi5-<ver>.update.tar.zst`, SHA-256 aus `SHA256SUMS`. Artefakte sind nach dem ersten Deploy nicht mehr löschbar (Nachvollziehbarkeit).
2. Deployment **pro Gerät** (Devices → Deploy; es gibt derzeit weder API noch Gruppen-Rollouts, nur ein anstehendes Deployment je Gerät). Gestufter Rollout organisatorisch: erst Labor-Drucker, dann Pilotkunden, dann Rest; Tags im Dashboard zur Kennzeichnung (`duet`, `pilot`, `prod`).
3. Gerät (Stand 2026-09-12, aus `rpi-connect-ota` 1.3.14 und `rpi-connect-lite` 2.12.2 ermittelt): `rpi-connectd` meldet das Deployment per D-Bus an den Root-Dienst `rpi-ota-connector`, der das Bundle streamend nach `/dev/disk/by-slot/other/{boot,system}` schreibt und mit dem Paket-Default `AutoReboot=true` sofort `reboot '0 tryboot'` auslöst. **`AutoReboot=false` hält den Neustart nicht zurück:** der Connector ruft dann `RebootPrompt` auf `com.raspberrypi.Connect1.RemoteUpdateManager` (rpi-connectd) auf, geht nur bei der Antwort `false` in `…WAIT`, bei `true` oder fehlgeschlagenem Aufruf aber in `TRYBOOT`; rpi-connectd 2.12.2 (neueste Version im RPi-Archiv) implementiert die Methode nicht, der Aufruf schlägt also immer fehl. Laborlauf 2026-09-12: Neustart mitten im Druck, `mp-ota-gate` sah nie einen `WAIT`-Zustand. Deshalb schaltet `mp-ota-gate.timer` (Layer `mp-dsf`, minütlich, erstmals 5 min nach Boot) seither den Dienst `rpi-connect-ota.service`: läuft nur, solange RRF per `CodeConsole -c 'M409 K"state.status"'` `idle` meldet oder der laufende Slot noch nicht committet ist; sonst wird er gestoppt und das Deployment bleibt im Dashboard „Pending“. Restfenster: die Minute zwischen Druckstart und nächster Prüfung. `mp-connect` prüft nur noch im Build, dass `AutoReboot=true` und `AutoCommit=true` die Paket-Defaults sind. Nach dem Boot in den neuen Slot erkennt der Connector den Tryboot (Device-Tree `/chosen/bootloader/tryboot`, Zustandsdatei) und committet mit `AutoCommit=true` sofort per `rpi-slot-tryboot > /bootfs/autoboot.txt`. Der „Health-Check“ ist damit nur: Linux kam bis zum Start des Connectors. Tryboot selbst erkennt nichts, es ist ein einmaliges Bootloader-Flag; ohne neu geschriebene `autoboot.txt` startet der nächste Reset den alten Slot. Ein Hänger ohne Panic bleibt hängen (kein Hardware-Watchdog konfiguriert), erst ein Stromzyklus bringt Slot A zurück.
4. Voraussetzung auf dem Gerät: `RPI_CONNECT_EXPERIMENTAL_OTA=t` (Layer) bzw. `rpi-connect ota on`; Zustände im Dashboard: Pending (solange das Gate den Connector gestoppt hält) → In Progress → Succeeded/Failed; Logs `journalctl -t rpi-ota-connector -t mp-ota-gate -t mp-dsf-firmware`.
5. Timing für Drucker: Der Connector läuft nur, solange RRF `idle` meldet (nicht bei Druck, Pause, Abbruch, Update oder unerreichbarem DCS), also wird ein Deployment erst zwischen zwei Drucken installiert und neu gestartet. Organisatorisch bleibt „Labor zuerst, dann Piloten“. **Im Labor zu verifizieren:** (a) Deployment bei laufendem Druck anlegen: `systemctl is-active rpi-connect-ota` ist `inactive`, Journal `mp-ota-gate` meldet den Stopp, Dashboard bleibt „Pending“, kein Neustart (Prüfung vom 2026-09-12 mit dem alten Gate negativ, mit dem neuen offen); (b) nach Druckende startet der Connector binnen einer Minute, installiert und startet neu, Journal `mp-ota-gate` und `rpi-ota-connector`; (c) nach dem Boot in den neuen Slot ist der Slot committet und das Deployment „Succeeded“, bevor das Gate den Connector erstmals anfasst (5 min); (d) `getcap /opt/dsf/bin/DuetControlServer` zeigt die File-Capabilities aus dem Postinst (sonst behandelt DCS `-u` als externes Programm, was für M997 reicht, aber protokolliert werden soll).
6. Firmware: `mp-dsf-firmware.service` (Layer `mp-dsf`, jeder Boot, nach `duetcontrolserver` und `rpi-connect-ota`) wartet bis zu fünf Minuten, bis `autoboot.txt` den laufenden Slot als Default nennt (Vergleich mit `rpi-slot-tryboot`), dann bis RRF `idle` meldet, und ruft `DuetControlServer -u` auf. Jeder Slot flasht so seine eigene Firmware, auch nach einem Rollback (Vergleich ist „ungleich“, nicht „neuer“). Der Flash liegt zeitlich nach dem Commit; ein abgebrochener Flash wird vom Bootloader nicht zurückgenommen.
7. **TODO (nach dem Laborlauf, nicht vorher):** `AutoCommit=false` und eigener Commit erst nach erfolgreichem Firmware-Flash: `mp-dsf-firmware` ruft nach `DuetControlServer -u` und `M115`-Kontrolle die D-Bus-Methode `Commit` auf `com.raspberrypi.ota`, bei Fehlschlag `Rollback`. Damit respektiert der Tryboot die Firmware wirklich. Hängt an undokumentiertem Verhalten des Connectors (Zustände `TRYBOOTED`/`COMMITWAIT`, Verhalten bei Stromausfall vor dem Commit: Slot A würde dann mit neuer Firmware starten und sie per eigenem `mp-dsf-firmware` zurückflashen, was den Mechanismus symmetrisch hält). Erst umsetzen, wenn (a) bis (d) aus Punkt 5 bestätigt sind.

### Rollback
- Automatisch: Bootloader-Tryboot fällt bei Boot-Fehler (Panic → `kernel.panic=1` → Reset) auf `[all] boot_partition` zurück. Einen eigenen Health-Check hat rpi-connect-ota nicht; es committet, sobald es nach dem Boot läuft (unser Bundle trägt keine `checkboot`-Scripts).
- Manuell per Connect: vorheriges Artefakt erneut deployen (Artefakte bleiben registriert). Auch dabei läuft der Connector erst bei `idle` los.
- Manuell per Shell: `rpi-slot-tryboot > /bootfs/autoboot.txt` und `reboot '0 tryboot'` (Wechsel in den anderen Slot; Commit durch erneutes Schreiben nach erfolgreichem Boot). `/persistent` bleibt bei beidem unangetastet; Konfigurationsdateien werden beim Boot vom dann aktiven Slot gepusht (ältere DWC/Config zurück), geschützte Dateien bleiben. Die Firmware folgt beim nächsten Boot nach dem Commit oder sofort mit `systemctl start mp-dsf-firmware`.

### Nachweise (Maschinenverordnung)
Je Release unveränderlich im GitHub-Release: SBOM, `release.json`, `deployed.json`, `SHA256SUMS(.minisig)`, Build-Log (Workflow-Run), Tag. Je Gerät: Connect-Deployment-Historie plus Inbetriebnahmeprotokoll. Damit ist für jeden Drucker jederzeit belegbar, welcher Softwarestand (inkl. RRF-Firmware und CHX350-Konfiguration) wann ausgerollt wurde.

## Secure Boot (Vorbereitung, Start Januar 2027)

Stand 2026-12-17. Nichts davon ist umgesetzt oder entschieden. Die Drucker-Rechner (Duet-Pi und HMI) sollen ab Januar 2027 mit Secure Boot ausgeliefert werden; die Maschinenverordnung gilt ab dem 20. Januar 2027. Grundlage sind `raspberrypi/usbboot` (7def881: `docs/secure-boot.md`, `secure-boot-recovery5/`), `raspberrypi/rpi-eeprom` (21f50c3: README, `firmware-2712/release-notes.md`), `raspberrypi/rpi-sb-provisioner` (1ea2a1b: `docs/`, `service/rpi-idp-provisioner.sh`) und dieses Repo auf Stand 2efafe0.

### Ablauf beim Start (Pi 5, BCM2712)

1. Der BootROM prüft das `bootsys` im SPI-EEPROM. Mit Secure Boot muss es von Raspberry Pi signiert **und** mit unserem Schlüssel gegengezeichnet sein. Beim Pi 4 reicht die Signatur von Raspberry Pi.
2. `bootsys` liest unseren öffentlichen Schlüssel aus dem EEPROM und vergleicht ihn mit dem Hash im OTP. Die EEPROM-Konfiguration (`bootconf.txt`) muss mit unserem Schlüssel signiert sein (`bootconf.sig`).
3. `bootmain` lädt `boot.img` und `boot.sig` (SHA-256, Zeitstempel, RSA-Signatur), prüft beide und startet ausschließlich aus dieser Ramdisk. Schlägt eine Prüfung fehl, versucht der Bootloader den nächsten Eintrag in `BOOT_ORDER`.
4. Geprüft sind damit Firmware, `config.txt`, Device Tree samt Overlays, Kernel und Initramfs. Was danach geladen wird (Systempartition, `/persistent`), prüft der Bootloader nicht.

Das Image hat das nötige Format seit rc.49 (Upstream bb4dbee, PR #49): Jeder Boot-Slot enthält `boot.img`, daneben `config.txt` mit `boot_ramdisk=1`. Signiert wird über `image.bootsign_cmd` ([bin/bootimg](bin/bootimg), [layer/base/image-base.adoc](layer/base/image-base.adoc), Beispiel [examples/signed_ota](examples/signed_ota/README.md)). Ist es nicht gesetzt, warnt der Build nur und lässt `boot.img` unsigniert.

### Schlüssel: kein Zertifikat

- Es gibt kein X.509-Zertifikat, keine Zertifizierungsstelle und kein Ablaufdatum, und nichts davon kommt von Raspberry Pi. Nötig ist ein selbst erzeugtes RSA-2048-Schlüsselpaar (Signatur PKCS#1 v1.5 über SHA-256). Andere Schlüssellängen und EC-Schlüssel nimmt der Bootloader nicht an.
- Beim Provisionieren schreibt `rpiboot` (`program_pubkey=1`) den SHA-256-Hash des öffentlichen Schlüssels ins OTP. Das ist unwiderruflich: Danach lässt sich weder Secure Boot abschalten noch ein anderer Schlüssel eintragen.
- Folge: Ist der private Schlüssel verloren, bekommen diese Geräte keine Updates mehr. Ist er gestohlen, sind sie dauerhaft offen. In beiden Fällen hilft auf dem Gerät nur der Tausch des Pi 5.
- Aufbewahrung: Den Schlüssel offline erzeugen, auf ein PKCS#11-Token (HSM) laden und das Backup getrennt verwahren, als zweites Token oder verschlüsselt im Schließfach. Das Token muss RSA-2048 mit `CKM_SHA256_RSA_PKCS` beherrschen und von p11-kit geladen werden können; dann nutzen es `rpi-eeprom-digest -H`, `update-pieeprom.sh -H` und der Provisioner (`CUSTOMER_KEY_PKCS11_NAME`). Ein Schlüssel, der nur in einem Token erzeugt wurde, nicht exportierbar ist und kein Backup hat, ist hier zu riskant.

### Wer signiert was

| Was | Wann | Womit |
|---|---|---|
| Hash des öffentlichen Schlüssels ins OTP | einmal je Gerät | rpi-sb-provisioner über USB (`rpiboot`) |
| EEPROM: Gegensignatur des `bootsys`, `bootconf.sig` | beim Provisionieren und bei **jedem** späteren Bootloader-Update | Provisioner bzw. `update-pieeprom.sh -f` (usbboot), `rpi-sign-bootcode` (rpi-eeprom) |
| Boot-Slots im IDP-Archiv | beim Provisionieren | Der Provisioner signiert sie selbst (`rpi-idp-provisioner.sh`), das IDP kann unsigniert bleiben. |
| `boot.img` im OTA-Bundle | im Build | `image.bootsign_cmd`; ohne Signatur startet der neue Slot nicht |

Überall wird derselbe Schlüssel verwendet. Signiert wird nicht auf den GitHub-gehosteten Runnern (`ubuntu-24.04-arm`): Upstream ([examples/signed_ota](examples/signed_ota/README.md)) verlangt einen eigenen Rechner, der keinen fremden Code baut. Möglich sind ein Self-hosted Runner mit dem Token, nur für Release-Tags, oder ein `bootsign_cmd`, das per SSH einen Signierrechner aufruft (Beispiel in `image-base.adoc`). PR-Builds bleiben unsigniert.

### Schlüsselwechsel

- Auf einem provisionierten Gerät ist kein Schlüsselwechsel möglich: Das OTP hat genau einen Platz für den Hash, und eine Zertifikatskette gibt es nicht. `revoke_devkey` sperrt nur den Entwicklungsschlüssel von Raspberry Pi, `program_arb` nur alte Bootloader-Versionen. Letzteres ist auf dem Pi 5 laut Release-Notes vom 2026-10-29 noch nicht umgesetzt.
- Möglich ist ein neuer Schlüssel für neue Geräte. Der Provisioner verwaltet mehrere Schlüssel, und die Fertigungsdatenbank speichert je Gerät `customer_key_fingerprint` und `customer_key_label`. Jeder Schlüssel muss dann so lange erhalten bleiben, wie es Geräte damit gibt. Jedes Release braucht ein OTA-Bundle je Schlüssel, weil `boot.sig` in der Boot-Partition liegt, und in Connect muss jedes Gerät das passende bekommen, etwa über einen Tag je Schlüssel.

### Rückroll-Zähler

Der Bootloader prüft bei `boot.img` nur die Signatur, keine Version. Jedes jemals signierte `boot.img` bleibt deshalb startbar, und die signierten Abbilder liegen öffentlich in den GitHub-Releases. Wer auf die Boot-Partition schreiben kann, kann ein Gerät auf ein älteres Release mit bekannter Lücke zurücksetzen. Schreiben kann, wer root auf dem Gerät ist, wer die NVMe in der Hand hat oder wer Zugriff auf das Connect-Konto hat. Connect prüft nur die SHA-256-Prüfsummen, die beim Anlegen des Deployments eingetragen werden, aber keine Signatur.

Abhilfe im Image. Quellen: Whitepaper RP-003611-WP „Using one-time programmable (OTP) memory on Raspberry Pi SBCs“ (Version 3, Build 12.06.2026, als Draft markiert) und `config_txt/conditional.adoc` in `raspberrypi/documentation` (691dd27).

- **Sicherheitsversion statt Release-Nummer.** Jedes signierte `boot.img` trägt eine Sicherheitsversion n. Sie steigt **nicht** mit jedem Release, sondern nur, wenn ein Release ältere Stände sperren soll, etwa nachdem eine Sicherheitslücke geschlossen wurde. Releases mit gleichem n bleiben untereinander austauschbar: Der Rollback per Tryboot und das Zurückspielen eines älteren Releases über Connect funktionieren wie bisher. Erst nach einer Erhöhung starten Releases mit kleinerem n auf diesem Gerät nicht mehr, auch nicht im anderen Slot. Die Zahl der Erhöhungen ist begrenzt (siehe Platz).
- **Platz.** Es gibt acht Kunden-OTP-Zeilen zu je 32 Bit, angesprochen mit Index 0–7: so in der Schreib-API (`start_num`), in `config.txt` (`cust_otp0`–`cust_otp7`) und in den Bootloader-Notes. Die Tabelle im Whitepaper nennt für den Pi 5 die Zeilen 74 bis 84, also elf; wir planen mit acht. Bits lassen sich nur von 0 auf 1 setzen. Als Strichliste geführt (Zähler = Zahl der gesetzten Bits, lückenlos ab Bit 0) reicht eine Zeile für 32 Erhöhungen. Die übrigen Zeilen bleiben frei.
- **Prüfen.** Ist Bit n gesetzt, ist der Zähler größer als n, und das Abbild darf nicht starten. Das kann schon die Firmware prüfen: `config.txt` kennt seit Bootloader 2026-02-06 den Filter `[cust_otpN&MASK]`, und die `config.txt` im signierten `boot.img` ist mitgeprüft. Der Abschnitt könnte dem Initramfs über `cmdline=` ein Sperrkennzeichen mitgeben, worauf es den Start mit einer Meldung abbricht. Alternativ liest das Initramfs die Zeile selbst (`vcmailbox 0x00030021`). Welcher Weg sauber abbricht, ist am Gerät zu klären.
- **Erhöhen.** Das geschieht per `vcmailbox 0x00038021`, wobei die Zeile immer als Obermenge des aktuellen Werts geschrieben wird. Erhöht wird nur von einem Release, das dafür ausdrücklich markiert ist, und erst nach dem Commit des Slots, nicht schon im Tryboot. Sonst scheitert der Rückfall in den alten Slot an der eigenen Sperre.
- **Nie sperren.** Das Whitepaper beschreibt eine unwiderrufliche Sperre der Kunden-OTP-Zeilen (`vcmailbox 0x00038021 8 8 0xffffffff 0xaffe0000`). Danach lässt sich der Zähler nicht mehr erhöhen.
- **Zugriff.** Schreiben und Sperren gehen über `/dev/vcio`. Das gehört heute der Gruppe `video` (`10-vc.rules` aus `rpi-device-secpolicy`), und in dieser Gruppe ist das Konto `meltingplot` (`user1groups: adm,video` in [mp-base.yaml](meltingplot/config/mp-base.yaml)), also die Remote-Shell von Connect. Wer diese Shell hat, kann ohne root den Zähler hochtreiben (dann startet kein Release mehr) oder die Zeilen sperren (dann lässt sich nichts mehr sperren). Das gilt schon heute: Bits, die jetzt jemand setzt, verderben den Zähler, bevor es ihn gibt. Connect braucht nur `/dev/vcio_crypto`. Deshalb sollte `/dev/vcio` vor der Einführung des Zählers auf root beschränkt werden, wie es die Bootloader-Notes vom 2026-11-16 unter Secure Boot ohnehin empfehlen. Am Gerät ist das nicht geprüft.
- **Die Prüfung muss im ersten signierten `boot.img` stecken.** Alles, was vorher signiert wird, bleibt sonst ein dauerhafter Weg zurück.

### Mehrstufiger Boot (geprüft, nicht entschieden)

Idee: Der Root-Schlüssel (HSM, Backup im Schließfach) signiert nur eine selten geänderte Stage 1. Sie enthält den öffentlichen Teil eines Sub-Keys, mit dem die CI jedes Release (Stage 2) signiert. Den Sub-Key tauscht man, indem man eine neue Stage 1 ausrollt.

- Ohne Rückroll-Zähler bringt der Tausch nichts. Eine alte, Root-signierte Stage 1, die Sub-Key 1 vertraut, liegt öffentlich in den Releases. Wer den geleakten Sub-Key 1 hat und auf die Boot-Partition schreiben kann, spielt sie zurück und legt eine eigene Stage 2 daneben. Das geht auch auf Geräten, die die neue Stage 1 schon bekommen hatten. Wer nicht schreiben kann, kommt auch mit dem Schlüssel nicht weiter.
- Mit Zähler (Stage 1 prüft ihre Version gegen das OTP, die neue Stage 1 erhöht den Zähler nach dem Commit) ist jedes Gerät gerettet, das das Update bekommen hat. Verlorene oder dauerhaft offline stehende Geräte bleiben kompromittiert.
- Beim Root-Schlüssel bleibt alles, was die Firmware vor Stage 1 verarbeitet: Bootloader-Updates, `config.txt` mit den Overlays und Stage 1 selbst samt ihrem Kernel. Gegen ein Leak des Root-Schlüssels hilft auch der Zähler nicht, weil man damit eine Stage 1 mit beliebig hoher Version signieren kann.
- Der Sub-Key läge als Secret in jedem Tag-Build der GitHub-CI. Die Sicherheit der Geräte hängt dann an ihm; mit Zähler ist der Schaden eines Leaks begrenzt, ohne nicht.
- Der Pi 5 startet aus `boot.img` direkt einen Kernel, einen Zwischenlader bringt rpi-image-gen nicht mit. Jede der folgenden Varianten wäre ein Eigenbau neben Upstream, der bei jedem Firmware- und Kernel-Update mitgetestet werden muss:

| Variante | Ablauf | Offene Punkte |
|---|---|---|
| U-Boot | U-Boot prüft ein mit dem Sub-Key signiertes FIT-Image (Kernel, Initramfs, DTB). | Ob U-Boot auf dem BCM2712 NVMe über PCIe kann, ist ungeprüft. Die Slot-Wahl per Tryboot muss U-Boot übernehmen. |
| Mini-Linux mit kexec | Stage 1 prüft Kernel, Initramfs und DTB von Stage 2 und springt per kexec hinein. | Der Kernel startet zweimal (Startzeit). kexec auf dem Pi 5 (RP1, PCIe) ist unerprobt. Die Overlays aus `config.txt` muss Stage 1 selbst anwenden. |
| Nur Systempartition | `boot.img` bleibt Root-signiert. Das Initramfs prüft einen mit dem Sub-Key signierten dm-verity-Root-Hash der Systempartition. | Nutzt Standardmechanismen und schließt nebenbei die Verity-Lücke (siehe unten). Hilft aber nur, wenn `boot.img` zwischen Releases gleich bleibt, also Kernel und Firmware bewusst festgehalten werden. |

Mehrstufig lässt sich später per OTA nachrüsten: Im OTP steht nur der Hash des Root-Schlüssels, die Stufen sind Inhalt von `boot.img`. Nur der Rückroll-Zähler muss von Anfang an dabei sein.

### Kunde ohne Secure Boot (Festlegung 2026-12-17)

**Es gibt per Design keinen Weg aus Secure Boot heraus.** Verlangt ein Kunde ein Gerät ohne Secure Boot, bekommt er einen neuen Raspberry Pi 5, auf dem noch kein Schlüssel ins OTP gebrannt ist.

- Wir signieren nie ein `boot.img`, das ungeprüften Code startet, auch nicht an ein einzelnes Gerät gebunden. Auch ein späterer mehrstufiger Boot bekommt keinen Modus ohne Prüfung.
- Geprüft und verworfen wurde ein Entsperr-Abbild nach dem Android-Muster: ein signiertes `boot.img`, das danach ungeprüft startet, mit einer Signatur je Gerät, die an die 64-Bit-Seriennummer gebunden ist. Gründe:
  - Ohne Bindung wäre es ein Generalschlüssel für die ganze Flotte.
  - Auch mit Bindung bliebe der Bootloader an unsere Signatur gebunden.
  - Die Firmware kann den Startzustand gegenüber Dritten nicht bestätigen. Kundencode könnte weiter mit der Geräteidentität signieren (Connect, Gerätebindung im Audit-Log).
  - Einen umkehrbaren Sperrzustand in Hardware hat der Pi nicht, es gibt weder RPMB noch TEE.
- Mit dem Tausch wird der Kunde Hersteller im Sinne der Maschinenverordnung.
- Liegt `/persistent` dann in LUKS mit dem Geräteschlüssel, kann der neue Pi es nicht entschlüsseln. Daten, die der Kunde behalten will, müssen vor dem Tausch heraus. Wie das abläuft, ist offen.
- Offen ist auch, was mit dem alten Pi geschieht. Er bleibt auf unseren Schlüssel gebrannt und könnte in einem anderen Drucker weiterlaufen.

### Folgen für Image, Build und Inbetriebnahme

- **Inbetriebnahme:** Die SD-Installerkarte ([mp-installer.yaml](meltingplot/config/mp-installer.yaml)) kann Secure Boot nicht einschalten, weil das OTP nur über `rpiboot` per USB beschrieben wird. Auf einem Gerät mit Secure Boot startet sie unsigniert auch nicht mehr. Ab dann provisioniert ein Pi 5 mit rpi-sb-provisioner, das Gerät hängt per USB-C im RPIBOOT-Modus daran. Der Provisioner erledigt:
  - das IDP schreiben;
  - die Bootloader-Konfiguration setzen: `BOOT_ORDER` passend zur NVMe, und `PSU_MAX_CURRENT=5000` muss in die Datei unter `RPI_DEVICE_BOOTLOADER_CONFIG_FILE`;
  - den Geräteschlüssel im OTP anlegen (für Connect und LUKS);
  - auf Wunsch JTAG sperren (`RPI_DEVICE_LOCK_JTAG`) und den EEPROM-Schreibschutz setzen (`RPI_DEVICE_EEPROM_WP_SET`).

  NVMe: `trait: { hw:storage:nvme: true }` + `storage_type: nvme` bzw. `RPI_DEVICE_STORAGE_TYPE=nvme`. Die `identity.conf` bleibt offen, siehe [Inbetriebnahme](#inbetriebnahme-eines-druckers-phase-1-sdnvme-per-imager) („Später (Phase 1b, Secure Boot)“).
- **Bootloader-Updates im Feld:** Jedes EEPROM-Abbild braucht unsere Gegensignatur, und `rpi-eeprom-update` prüft Secure Boot nicht. Der automatische Dienst ist in den A/B-Images aus (`rpisec_eepromupd=n` bei Slot-Boot, [family-secpolicy-base.yaml](layer/rpi/device/family-secpolicy-base.yaml)) und muss es bleiben. Für spätere Bootloader-Updates, etwa wenn Connect einen neueren Mindeststand verlangt, fehlt ein signierter Weg.
- **Systempartition:** Der Build erzeugt `system.verity` und `system.roothash` ([genimage.cfg.in.erofs](image/gpt/ab_userdata/genimage.cfg.in.erofs)), aber beides landet weder auf der Platte noch in der Kernel-Befehlszeile. Wer die NVMe in der Hand hat, kann `system_a`/`system_b` ändern, und der Pi startet das. Es gibt zwei Möglichkeiten:
  - dm-verity verdrahten bzw. Upstream verfolgen;
  - `pmap: crypt`/`cryptslots`: Das System liegt dann in LUKS mit dem Geräteschlüssel, ist unlesbar, aber Änderungen werden nicht erkannt.

  Bisher geplant war `cryptdata`, also nur `/persistent` ([customize15-cryptroot](image/gpt/ab_userdata/image.d/hooks/customize15-cryptroot)).
- **Zugriff auf die Firmware:** `lock_device_private_key=1` ist im config.txt-Template gesetzt; seit Bootloader 2026-11-16 ist es unter Secure Boot ohnehin Standard. Die Release-Notes vom selben Tag empfehlen, `/dev/vcio` unter Secure Boot einzuschränken. Heute gehört es der Gruppe `video` (`10-vc.rules` aus `rpi-device-secpolicy`, `11-mp-vcio.rules` aus `mp-connect`). Für den Rückroll-Zähler ist die Einschränkung Pflicht, siehe dort.

### Vorschlag für Januar 2027 (nicht entschieden)

1. Einstufig starten: Root-Schlüssel im HSM, Backup im Schließfach. Signiert wird über `bootsign_cmd` auf einem Signierrechner, den nur Release-Tags erreichen, mit Freigabe per PIN oder Berührung.
2. Vorher `/dev/vcio` auf root beschränken, dann den Rückroll-Zähler ins erste signierte `boot.img` einbauen (Prüfung in `config.txt` oder im Initramfs). Er wird nur erhöht, wenn ein Release ältere Stände sperren soll.
3. Einen mehrstufigen Boot bei Bedarf später per OTA nachrüsten.

### Offene Entscheidungen

- Ein Schlüssel für Duet und HMI oder je Rolle einer; neuer Schlüssel für neue Geräte nach Zeitplan (z. B. pro Jahr) oder nur bei Verdacht.
- HSM-Modell und Backup-Verfahren.
- Wo signiert wird: Self-hosted Runner oder `bootsign_cmd` per SSH.
- Einstufig oder mehrstufig, und wenn mehrstufig, welche Variante.
- Integrität der Systempartition: dm-verity oder `pmap: crypt`/`cryptslots`.
- Signierter Weg für Bootloader-Updates im Feld.
- Rückroll-Zähler: welche Kunden-OTP-Zeile, Prüfung in `config.txt` oder im Initramfs, und nach welchen Regeln ein Release als sperrend markiert wird.

### Test

Anders als ein Pi 4 startet ein Pi 5 ein signiertes EEPROM nur, wenn der Schlüssel schon im OTP steht (usbboot `secure-boot-recovery5/README.md`). Ein signiertes `boot.img` lässt sich vorher mit `rpi-eeprom-digest -v` prüfen und auf einem Gerät ohne Secure Boot mit `boot_ramdisk=1` starten; die Signatur wird dabei aber nicht geprüft. Für den echten Test brauchen wir mindestens einen Pi 5, den wir dafür opfern. Einige Pis ohne Secure Boot bleiben für die Entwicklung. Das OTP wird nur nach ausdrücklicher Freigabe gebrannt.

## Weitere Ziele (nur Notizen)

- Secure Boot: siehe [Secure Boot (Vorbereitung, Start Januar 2027)](#secure-boot-vorbereitung-start-januar-2027). IDP bleibt aktiv (Default bei `hw:device:rpi`); Deploy liefert `<name>.idp.tar.zst` für rpi-sb-provisioner.
- SBOM (syft, `sbom-base`) pro Build archivieren – Nachweis für die Maschinenverordnung.
- HMI (Phase 2): `mp-base.yaml` teilen; Ziel-Config `hmi-pi5.yaml` mit eigenen App-Layern (GUI, NetworkManager/WLAN + NAT/DNS/NTP für 10.42.0.0/24, `motion` mit Kameramodul via libcamera/`camera_auto_detect=1`, Stream-Verteilung). `mp-net-static` entfällt dort. `system_part_size` beim HMI deutlich größer (GUI-Stack).

## Erster Durchstich – was fehlt (Stand 2026-09-10)

Ziel des Durchstichs: lokaler Build → SD flashen → Pi5 bootet, DSF spricht mit dem Duet-Board, DWC erreichbar, Connect angemeldet.

**Harte Blocker**
1. **Build-Umgebung WSL2** (Ubuntu 24.04, systemd läuft, 864 GB frei): keines der Build-Werkzeuge ist installiert (`podman`, `mmdebstrap`, `qemu-user-static`, `zstd`; binfmt für aarch64 nicht registriert). Nötig: `sudo apt-get install binfmt-support qemu-user-static debian-archive-keyring`, `sudo update-binfmts --enable qemu-aarch64`, `sudo ./install_deps.sh`, rootless-podman prüfen (`/etc/subuid`, `podman unshare true`). Erster Smoke-Test: `./rpi-image-gen build -c config/trixie-minbase-ab.yaml` (unverändertes Upstream-Beispiel).
2. **Vigil für DWC 3.7**: erledigt – Pre-Release `v1.3.0-beta.1` (2026-09-10) mit `Vigil-1.3.0-beta.1-dwc37.zip`, SHA-256 `acc7e7c1…ca32`, ist gepinnt (Pre-Releases sind für RC-Images erlaubt, s. Release-Gate).
3. **`dsf-python` für DSF 3.7**: Pin `3.7.0b1` (einzige 3.7-Version auf PyPI); Kompatibilität mit DSF `3.7.0~rc.1` im Labor prüfen.
4. **Implementierung** selbst: alle Layer, Configs, Overlays, Hooks aus diesem Plan (Schritte 1–5 unten), inkl. Klärung der Chroot-Unbekannten (`/opt/dsf/sd/www`-Symlink, DSF-Postinst, 3.7-Schema von `config.json`/`plugins.json`).

**Eingaben, die nur du liefern kannst**
5. SSH-Public-Keys der Admins für `keys/authorized_keys` (ohne Key kein Zugang, Konto hat kein Passwort).
6. Raspberry-Pi-Connect-Konto: für Labor reicht ein persönlicher Auth-Key (`rpuak_…`, 6 h gültig); für die Serie ein Organisations-Account (`rpoak_…`, API-Token).
7. Labornetz: der Duet-Pi erwartet Gateway/DNS/NTP 10.42.0.1 mit Internet (für Connect). Ohne HMI-Pi entweder einen Laborrouter auf 10.42.0.1 legen oder für den Durchstich `mpnet.*` per CLI (`-- IGconf_mpnet_address=… IGconf_mpnet_gateway=…`) auf das vorhandene Netz setzen.
8. Hardware: Pi5, SD ≥ 16 GB (Connect-OTA-Mindestgröße), Duet-3-Board am SBC-Ribbon. Board-Firmware wird von `mp-dsf-firmware` beim ersten Boot auf 3.7.0-rc.1 gebracht (Slot A ist ab Werk committet); `chx350-config` ist auf RRF 3.6.1 geschrieben – Fehler in `config.g` unter 3.7 sind möglich, blockieren den Durchstich aber nicht.

**Nicht nötig für den Durchstich** (danach): öffentlicher Fork + CI + Release, OTA-Zyklus über Connect (braucht zwei Builds), `mp-growfs`-Feinschliff, Secure Boot, HMI.

## Umsetzungsschritte

0. Diesen Plan als `docs/meltingplot-duet-pi5-plan.md` ins Repo übernehmen und auf einem neuen Branch `meltingplot` committen (Master bleibt Upstream-Stand).
1. `meltingplot/`-Baum, `.gitignore` (`secrets/`), Key + avahi-Service aus dem DuetPi-Klon übernehmen; Submodule `meltingplot/chx350-config` (Branch `3.7`) anlegen und Commit pinnen.
2. Layer `mp-suite-trixie`, `mp-net-static`, `mp-connect`, `mp-identity` (+ Overlay mit Identity-/Hostname-/Growfs-Units und Skripten, `identity.conf.example`).
3. Layer `mp-duet-hw`, `mp-dsf` (+ `mp-dsf.d/` mit apt, skel, Overlay, Postbuild-Assert).
4. Configs `mp-base.yaml`, `duet-pi5.yaml`; Deploy-Hook `hooks/deploy20-mp-release`; Validierung ohne Build: `./rpi-image-gen layer --describe mp-dsf`, `./rpi-image-gen metadata --lint`, `./rpi-image-gen config -S ./meltingplot -c duet-pi5.yaml`.
5. Lokaler Build (WSL2), Flash per Imager + Identity-Datei, Gerätetests (unten).
6. CI-Workflow `.github/workflows/meltingplot-duet-pi5.yml`, erster Tag `duet-pi5/v0.1.0-rc.1` → GitHub-Pre-Release (Release-Gate erlaubt Vorabversionen); Artefakt in Connect registrieren, OTA-Zyklus im Labor. Finale Tags ohne Suffix erst, wenn DSF 3.7.0, Vigil und dsf-python final sind.
7. README mit Build-, Inbetriebnahme-, OTA- und Rollback-Ablauf; Inbetriebnahmeprotokoll-Vorlage.

## Verifikation

Build (WSL2/x86: `install_deps.sh`, binfmt/qemu-user-static, podman; vgl. [getting_started.adoc](getting_started.adoc)):
```
./rpi-image-gen build -S ./meltingplot -c duet-pi5.yaml            # lokal: artefact.version = 0.0.0-dev.<Zeitstempel>
./rpi-image-gen build -S ./meltingplot -c duet-pi5.yaml -- IGconf_artefact_version=0.1.0-rc.1
```
Für den Durchstich ohne HMI-Netz zusätzlich `-- IGconf_mpnet_address=… IGconf_mpnet_gateway=… IGconf_mpnet_dns=… IGconf_mpnet_ntp=…` auf das Labornetz setzen. Erwartete Artefakte im Deploy-Verzeichnis: `mp-duet-pi5.img.zst`, `mp-duet-pi5.update.tar.zst`, `mp-duet-pi5.idp.tar.zst`, SBOM, Manifest, `release.json`, `SHA256SUMS`. Build-Zeit: Postbuild-Assert grün, Größe von `system.erofs` vs. `system_part_size` prüfen. Gegenprobe Release-Gate: `-- IGconf_artefact_version=0.1.0` muss mit Auflistung der Vorab-Pins abbrechen; ein absichtlich falscher `vigil_sha256` ebenfalls.

Auf dem Gerät (Pi5 an Duet3, erst SD, dann derselbe Image-Stand auf NVMe):
- `findmnt / /boot/firmware /persistent /opt/dsf/sd/sys`: `/` erofs ro aus `/dev/disk/by-slot/active/system`, `sd/sys` bind aus `/persistent/shared/...`; `journalctl -u persistent-shared-init -u mp-dsf-seed`; `ls -ln /opt/dsf/sd/sys` → UID 992, GID 986, `config.g` vorhanden; `/opt/dsf/sd/firmware/Duet3Firmware_*.bin` vorhanden.
- `ls -l /dev/spidev0.0 /dev/gpiochip0` (Gruppe gpio, 0660), `cat /sys/module/spidev/parameters/bufsiz` = 8192 (aus `spidev.bufsiz=8192` in der Kernel-Kommandozeile).
- `systemctl status duetcontrolserver duetwebserver`; `journalctl -u duetcontrolserver` zeigt „Connection to Duet established“; DWC über `http://10.42.0.2/` und `http://<hostname>.local/`; `M115` liefert Board-Version; `journalctl -u mp-dsf-firmware` zeigt den Vergleich und ggf. den Flash („All boards are up-to-date!“ oder „Updating firmware on mainboard…“).
- Zugang: `ssh meltingplot@10.42.0.2` nur mit Key; Passwort-Login per SSH abgelehnt (`PasswordAuthentication no`), lokaler Login am Konto gesperrt (`passwd -S meltingplot` → `L`), `sudo -n true` als `meltingplot` scheitert (seit 2026-09-28). `ssh -J meltingplot@<HMI> mpadmin@10.42.0.2` mit Nitrokey → `sudo -n true` klappt; `ssh mpadmin@127.0.0.1` und `ssh mpadmin@10.42.0.2` vom Gerät selbst (Connect-Shell) werden abgewiesen.
- `ip a`: nur eth0 mit 10.42.0.2, kein wlan0; `resolvectl status` DNS 10.42.0.1; `timedatectl` synchron; `rfkill list` leer.
- Inbetriebnahme: mit `identity.conf` (`printer_serial=042`, `connect_authkey=rpoak_…`) auf BOOTCONFIG booten → `hostname` = `meltingplot-chx-350-042-sbc`, `/persistent/common/etc/mp-identity` vorhanden, `identity.conf` enthält keinen Key mehr, `rpi-connect status` als `meltingplot` → signed in (`loginctl show-user meltingplot` Linger=yes), Gerät erscheint im Dashboard als `meltingplot-chx-350-042-sbc`, Remote-Shell funktioniert. Ohne Datei: Hostname `meltingplot-unprovisioned-<Pi-Serial>-sbc`, kein Sign-in. `lsblk`/`df -h /persistent` zeigt nach dem ersten Boot die volle Mediengröße (`mp-growfs`), `sgdisk -v` ohne Warnungen; auf 32-GB-SD und auf NVMe.
- Persistenz-Regressionstest: `sys/meltingplot/global-override.g` und `filaments/PETG/config-override.g` in DWC editieren, G-Code hochladen, Nozzle-Durchmesser setzen (`nozzle0.g`), zweimal rebooten → alles bleibt erhalten. Gegenprobe: `sys/config.g` in DWC editieren, rebooten → Änderung ist zurückgesetzt (image-owned). `printer-name.g` enthält nach dem ersten Boot `M550 P"meltingplot-chx-350-042-sbc"`, DWC zeigt diesen Namen, `M550` liefert keinen Fehler im Journal von DCS. Name per Makro auf „Halle 2 links“ setzen, rebooten → `hostname` = `halle-2-links`, DWC-Titel „Halle 2 links“, kein DCS-Fehler; dasselbe per `sudo mp-set-printer-name` als `mpadmin`; Gerät heißt in Connect weiterhin `meltingplot-chx-350-042-sbc` und trägt Tag `chx-350-042`; OTA-Slotwechsel und Rollback → Name bleibt. Gegenprobe: `M550 P"anderer Name"` in der Konsole → DCS-Fehlermeldung wie erwartet. Board bootet mit der CHX350-Konfiguration durch (`M122`, keine Fehler aus `config.g`, `daemon.g` läuft).
- DWC-Auslieferung: `findmnt /opt/dsf/sd/www` ist bind aus `/persistent/shared/...`, DWC lädt im Browser mit der 3.7-Version; nach OTA auf eine neue DWC-Version zeigt der Browser die neue Version, nach Rollback wieder die alte.
- Vigil: nach dem ersten Boot `ls /opt/dsf/plugins` zeigt `Vigil.json`, `Vigil/`; `journalctl -u duetpluginservice` ohne Traceback; `ps -o user,label,cmd -C python3` zeigt den Daemon als `dsf` mit dem Label `DuetPluginService//&DuetPluginService//dsf_plugin_py (enforce)`; DWC → Plugins → Vigil ist gestartet, Dashboard zeigt Zähler; `/opt/dsf/sd/Vigil/vigil_data.json` wächst; nach OTA/Rollback bleiben die Zähler erhalten. Upgrade-Test: zweites Image mit höherer `vigil_version` → nach Boot ist die neue Version aktiv, Daten unverändert.
- Plugin-Policy: `aa-status` zeigt `DuetPluginService`, `DuetPluginService//dsf_launcher`, `DuetPluginService//dsf_plugin_py` im Enforce-Modus und den Vigil-Prozess unter dem gestapelten Label `DuetPluginService//&DuetPluginService//dsf_plugin_py`; `journalctl -k` ohne `info="no new privs"`; ein DWC-only-Plugin-Zip über DWC installieren → erscheint in DWC, Dateien unter `/opt/dsf/sd/www`; ein fremdes SBC-Plugin (z.B. MeltingplotConfig-Zip, Python) installieren → Start schlägt fehl, `journalctl -k` zeigt `apparmor="DENIED"` (`open` auf `/opt/dsf/plugins/MeltingplotConfig/...` bzw. `exec`); ein Plugin mit Paketabhängigkeiten → Installation schlägt fehl. Nach Reboot in den anderen Slot bleibt das DWC-Plugin erhalten.
- OTA: zweiten Build mit neuer `artefact.version` erzeugen; erst manuell: `system.sparse`/`boot.sparse` per `simg2img`/`dd` auf `/dev/disk/by-slot/other/{system,boot}`, `rpi-slot-tryboot > /bootfs/autoboot.txt`, `reboot '0 tryboot'` → `readlink /dev/disk/by-slot/active/system` zeigt den anderen Slot, DSF verbunden, `/persistent/shared/opt/dsf` unverändert; Rollback durch Reboot ohne Commit prüfen. Danach über Raspberry Pi Connect: Artefakt aus dem GitHub-Release registrieren (URL + SHA-256 aus `SHA256SUMS`), pro Gerät deployen, Zustand Pending → Succeeded, `journalctl -t rpi-ota-connector`, aktiver Slot gewechselt, `/bootfs/autoboot.txt` committet; danach Rollback-Test durch Deploy des vorherigen Artefakts. Dabei per `dpkg -L rpi-connect-ota` und Journal die Health-/Commit-Logik dokumentieren.
- Pipeline: Tag `duet-pi5/v0.1.0-rc.1` → Workflow grün, GitHub-Pre-Release mit allen Assets, `release.json` enthält DSF `3.7.0~rc.1`, Vigil `1.3.0-beta.1`, chx350-config-Commit; Bundle-URL aus dem Release ist ohne Anmeldung abrufbar und die SHA-256 stimmt mit `SHA256SUMS`. Ein Tag ohne Suffix (`duet-pi5/v0.1.0`) schlägt am Release-Gate fehl, solange Vorab-Pins gesetzt sind.

## Risiken / beim Umsetzen klären

- ~~**Vor dem ersten Kundenrelease mit Duet3D klären und den DWC-Patch entfernen:**~~ Erledigt 2026-09-24 durch DWC aus dem Fork (Fix 13e0b5b4), Patch entfernt; ein Upstream-PR bei Duet3D bleibt sinnvoll, damit der Fork den Fix nicht dauerhaft trägt. Ursprünglicher Eintrag: Der Eingriff ins DWC-Bundle in `mp-dsf-configure` (Warnung „Laufwerk fast voll“, s. `mp-dsf` → Konsequenzen) ist ein Provisorium für die Laborimages und darf nicht in ein Release. Offen: Issue bzw. Pull Request bei Duet3D (DCS `GatherVolumeData` soll das Volume mit dem gcodes-Verzeichnis als Volume 0 liefern oder ein Read-only-Root überspringen; alternativ prüft DWC das Volume, das `directories.gCodes` trägt), dann auf die gepinnte Version mit dem Fix wechseln und den Block samt `case $DSF_VERSION` ersatzlos streichen. Bis dahin sollte das Release-Gate (`prebuild05-mp-release-gate`) einen Release-Build mit dem Patch abbrechen.

- DSF-Postinst unter mmdebstrap (`systemctl start`, `udevadm trigger`, `chown -R /opt/dsf/conf`) – im Build-Log prüfen; Fallback: Installation in einem customize-hook.
- `useradd` im `essential-hook` verfügbar (passwd ist Essential) – sonst `usermod -u 992` + `chown -R` im customize-hook vor der Skelett-Verschiebung.
- gpiochip-Nummerierung auf Pi5 mit Trixie-6.12-Kernel (`gpiochip0` = RP1; bei 6.6 war es `gpiochip4`) – mit `gpioinfo` prüfen, `GpioChipDevice` in `config.json` ggf. anpassen (Datei gehört uns, per OTA korrigierbar).
- .NET (`duetruntime`) auf dem 16K-Page-Size-Kernel `rpi-2712` – sollte laufen; Fallback v8-Kernel (siehe [examples/slim](examples/slim/)).
- 3.7 ist Release Candidate: Plugin-/Config-Schema (`config.json`, `plugins.json`) und die oben aus dem `master`-Quellcode zitierten Settings gegen die installierten Dateien im Chroot abgleichen; beim 3.7.0-Final `dsf_version`/`dsf_suite` umstellen und OTA-Bundle neu bauen.
- Apt mit `Architectures: arm64` gegen ein Repo ohne `binary-armhf` in einer multi-arch-Basis – prüfen, dass apt nicht meckert; sonst `debian-trixie-arm64` (nicht multi) verwenden.
- Auth-Key-Semantik (ein Gerät, Ablauf) und das „experimental“ Commit/Rollback-Verhalten von rpi-connect-ota – manuellen tryboot-Zyklus zuerst testen.
- avahi neben systemd-resolved: mDNS in resolved ist per Link standardmäßig aus, kein Port-5353-Konflikt – verifizieren.
- Vigil: `dsf-python==3.7.0b1` ist Beta; wenn Vigils Daemon damit gegen DSF 3.7.0~rc.1 Fehler zeigt, bleibt nur Warten auf ein neueres PyPI-Release (kein Fork/Patch im Image). DWC-seitige Aktivierung (`enabledPlugins`) auf dem Gerät verifizieren; notfalls einmal manuell „Start“ in DWC und die resultierende `dwc-settings.json` ins Skelett übernehmen.
- AppArmor auf dem `rpi-2712`-Kernel: `lsm=apparmor` muss greifen (`cat /sys/kernel/security/lsm`); das Profil darf DuetPluginService selbst nicht behindern (Socket-Zugriff, Zip-Entpacken); Denials im Labor mit `aa-complain` einsammeln, dann `enforce`.
- Wie `duetsd`/`duetwebcontrol` `/opt/dsf/sd/www` anlegen (Symlink auf `/opt/dsf/dwc`, echtes Verzeichnis oder gar nicht) war aus den Build-Skripten nicht ersichtlich – im ersten Chroot mit `ls -la /opt/dsf/sd` prüfen; der Hook 2b muss alle drei Fälle abdecken.
- DCS ruft beim Installieren beide PluginService-Instanzen; prüfen, dass die root-Instanz mit `DisableAppArmor: true` und totgelegtem apt für DWC-only-Plugins fehlerfrei durchläuft.
- `mp-growfs`: `growpart` auf GPT mit verschobenem Backup-Header – Reihenfolge `sgdisk -e` → `growpart` → `resize2fs` online im Labor auf SD und NVMe prüfen; bei Problemen alternativ `parted ---pretend-input-tty resizepart`.
- Raspberry Pi Imager: `.zst`-Support für „Use custom“ prüfen; sonst `zstdcat | dd`. Die Imager-eigenen Anpassungen (Hostname, WLAN, SSH) dürfen nicht genutzt werden.
- rpi-connect-ota: Ablauf, Zustände und D-Bus-Schnittstelle sind aus den Binaries von 1.3.14 rekonstruiert (siehe Rollout, Punkte 3 bis 7), nicht dokumentiert; die dort genannten Prüfungen (a) bis (d) vor dem ersten Kundenrollout im Labor abarbeiten. Das Format von `_contents_.yaml` ist in `raspberrypi/utils` (otamaker) dokumentiert; der Schlüssel `reboot_prompt` im artefact-Block wird vom Applicator zwar gelesen, ändert aber nichts am Neustartpfad (die Statusmeldung „tryboot required“ kommt unabhängig davon), deshalb liegt das Gate im Image und nicht im Bundle. Sobald eine rpi-connect-Version `RebootPrompt` implementiert, entscheidet Raspberry Pi über die Antwort, nicht der Drucker; das Gate über den Dienst bleibt deshalb auch dann die richtige Stelle. Deployments nur pro Gerät und ohne API → Rollout-Aufwand skaliert linear mit der Flotte; Management-API auf Deployment-Endpunkte beobachten.
- Öffentliches Repo: Review-Regel, dass nie Auth-Keys, private Schlüssel oder Kundendaten committet werden (`secrets/` bleibt gitignored, `keys/` enthält nur Public Keys); Secret-Scanning in GitHub aktivieren.
- `libnss-myhostname`/`/etc/hosts`: prüfen, dass `sudo` und DSF ohne `127.0.1.1`-Eintrag keine Auflösungsverzögerung zeigen; sonst `/etc/hosts` über `mp-hostname` nach `/run` rendern und per Bind-Mount überlagern.
