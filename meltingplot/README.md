# Meltingplot printer images

Images for the computers inside a Meltingplot printer, built with
[rpi-image-gen](../README.adoc). Each image has two root filesystems and is
updated over the air through Raspberry Pi Connect, so a printer can be brought
to a known software state and taken back off it if the new one misbehaves.

Two targets, both on `mp-base.yaml`:

| Config | Machine | Contents |
|---|---|---|
| `duet-pi5.yaml` | Raspberry Pi 5 on the Duet 3 mainboard of a CHX350 | DuetSoftwareFramework, Duet Web Control, the CHX350 printer configuration, the Vigil monitoring plugin, the backend of the CHX 350 operator interface, the QualityAssurance process data plugin |
| `hmi-pi5.yaml` | Raspberry Pi 5 operator panel of a CHX350, with touch display and camera | Duet Web Control from the printer SBC in a kiosk browser, the camera stream, and the router, DNS and time server for the printer network |

Each of them also has an installer card, `duet-pi5-installer.yaml` and
`hmi-pi5-installer.yaml` on `mp-installer.yaml`: an SD card image that writes
the A/B image to the empty NVMe drive of a new machine, with nobody at it (see
[From the installer card](#from-the-installer-card)).

The rest of this document describes the printer SBC. The operator panel is
in development; its design and open points are in
[docs/meltingplot-hmi-pi5-plan.md](../docs/meltingplot-hmi-pi5-plan.md). It
is released under tags `hmi-pi5/v<X.Y.Z>` by
`.github/workflows/meltingplot-hmi-pi5.yml`.

## How an image is put together

Two root filesystems, one persistent partition, and a small boot partition that
holds which of the two to start. Everything the machine writes lives on the
persistent partition and is visible from both root filesystems, so an update
and a rollback both keep it:

| Path | Belongs to | What happens on an update |
|---|---|---|
| `/`, `/boot/firmware` | the image | replaced wholesale, read-only at runtime |
| `/var` (without the journal) | the slot | reset to the new image's on the first boot of the slot |
| `/opt/dsf/sd/{sys,macros,filaments}` | the image | the new printer configuration replaces the old one |
| `/opt/dsf/sd/www` | the image | the new Duet Web Control replaces the old one |
| `/opt/dsf/conf/{config,plugins}.json` | the image | corrected by the update |
| `/opt/dsf/sd/firmware` | the image | flashed to the Duet boards once the new slot is committed |
| the files in `layer/mp-dsf.d/protected.list` | the machine | never touched |
| `/opt/dsf/sd/gcodes`, calibration files, `/opt/dsf/sd/{Vigil,QualityAssurance}`, `/home` | the machine | never touched |

That split is the reason a printer configuration change reaches every printer
through a release, while a customer's calibration, filament tuning and printer
name survive it. Editing an image-owned file on the device works until the next
boot, when it is put back.

The image-owned G-code under `sys` and `macros` is built with a line number and
a CRC-16 on every line (`tools/gcode_crc.py` from chx350-config), so a flipped
bit in a file makes DuetControlServer reject the line and abort the macro
rather than run altered code. The machine-owned files and `sys/dsf-config.g`
are left as they are. Checking the CRCs takes the DuetSoftwareFramework build
of our own from 3.7.0-rc.1+mp.7 on; the build stops with any other control
server, which would read the CRC as part of the code. An edit on the device
has to keep line number and CRC in step, or the line is rejected.

## Building

The build runs the way rpi-image-gen documents it, on a Debian or Ubuntu host.
That is also what the release workflow does, on a native arm64 runner, and what
the upstream CI does on x86, so nothing here is specific to this project. On
x86 (including WSL2 with systemd) the chroot's arm64 binaries run through
qemu-user-static, which the Debian package registers with the kernel and keeps
registered across reboots:

```bash
# once per machine: the upstream tool list plus qemu and binfmt from
# meltingplot/depends, through the upstream installer
sudo ./install_deps.sh meltingplot/depends
# apt inside the chroot runs as _apt and has to reach the key directory under
# work/, so every directory on the way there needs the execute bit
chmod o+x "$HOME"
```

Then, from the repository root:

```bash
mkdir -p meltingplot/.cache/apt
./rpi-image-gen build -S ./meltingplot -c duet-pi5.yaml \
   -- IGconf_sys_apt_cachedir="$PWD/meltingplot/.cache/apt"
```

`make build` runs the same command; `VERSION=1.2.0-rc.1` on the make line
passes a version, `make test` runs the shell library tests. The Makefile in
the repository root holds nothing but these commands.

The cache directory is optional; with it, a second build does not download the
Duet packages and the .NET runtime again. rpi-image-gen runs as a regular user
through rootless podman and never needs root itself. `./rpi-image-gen clean`
removes the work directory.

Artefacts land in `work/deploy-<version>/`:

| File | Purpose |
|---|---|
| `mp-duet-pi5-<version>.img.zst` | full image, for writing to an SD card or NVMe drive |
| `mp-duet-pi5-<version>.update.tar.zst` | update bundle, for Raspberry Pi Connect |
| `mp-duet-pi5-<version>.update.tar.zst.sha256sum`, `.manifest.sha256sum` | the bundle's two hashes, written by otamaker: of the whole archive, and of `_manifest_.yaml` inside it; see *Updating a fleet* |
| `manifest.zst` | the image's package list, one package and its version per line; not the bundle's manifest |
| `mp-duet-pi5-<version>.idp.tar.zst` | provisioning archive, for rpi-sb-provisioner |
| `filesystem-<version>.sbom.zst` | software bill of materials |
| `release.json`, `SHA256SUMS` | what went into this build, and its checksums |
| `SOURCE_DATE_EPOCH` | the timestamp every build step derived its dates from, deployed by rpi-image-gen |

A build without a version is a development build. The release workflow passes
the version from the git tag.

### The installer card

The installer card is built after the image, from the image's deploy
directory and at the image's version:

```bash
make installer VERSION=<version>        # CONFIG=hmi-pi5.yaml for the panel
# which runs
./rpi-image-gen build -S ./meltingplot -c duet-pi5-installer.yaml \
   -- IGconf_sys_apt_cachedir="$PWD/meltingplot/.cache/apt" \
      IGconf_artefact_version=<version> \
      IGconf_mpinst_image="$PWD/work/deploy-<version>/mp-duet-pi5-<version>.img.zst"
```

The build refuses an image that the `SHA256SUMS` beside it does not list with
the checksum it has, an image that the `release.json` beside it names as
another image or version, and an `rpi-eeprom` package whose Raspberry Pi 5
bootloader is older than `mpinst.bootloader_min` (2026-05-26, the first that
gives Raspberry Pi Connect the device identity). It builds in a chroot and a
deploy directory of its own, `work/deploy-mp-duet-pi5-installer-<version>/`,
so it replaces nothing of the image's build. That directory holds
`mp-duet-pi5-installer-<version>.img.zst`, its SBOM
`mp-duet-pi5-installer-<version>.sbom.zst`, and a `release.json` whose
`installer` entry names the image the card writes, its checksums, and the
bootloader version and settings the card installs.

The release workflow builds the card in the same job, right after the image,
and adds its image and SBOM to the release, with their lines in the one
`SHA256SUMS`; the card's `release.json` goes into the release notes.

### What is checked after a build

The SBOM is the input for three checks the release workflow runs once the
artefacts are out. None of them holds a release back, and none of them changes
the image; they are there so a problem in a shipped image is known, not so the
image never ships.

| Check | Covers | Result lands in |
|---|---|---|
| Dependabot, fed by the SBOM through the dependency submission API | the .NET packages of DuetSoftwareFramework, the Go modules of Raspberry Pi Connect, the Python packages | Security tab, Dependabot alerts |
| [grype](https://github.com/anchore/grype) | everything above, and the Debian packages from the Debian security tracker | Security tab, code scanning, for what has a fix; the full report in the `-audit` workflow artefact |
| [grant](https://github.com/anchore/grant) against `grant.yaml` | the licence of every package | job summary, and the `-audit` workflow artefact |

Dependabot is fed rather than left to read the repository because the image
has no manifest a dependency scanner would recognise; the SBOM syft writes
during the build is that manifest. GitHub's advisory database has no Debian
ecosystem, so Dependabot never sees the Debian packages and the kernel; that
gap is what grype is for. Alerts are only raised for the default branch, so
they reflect the last push to `meltingplot`, not the last tag. Most of what
grype finds in a Debian image has no fix in Debian yet, so only findings with
one reach the Security tab; a rebuild picks the fix up once it is packaged.
The unfiltered report, including the unfixed ones, is in the audit artefact.
The workflow also runs on a weekly schedule, since grype only knows what it
saw at the last build.

What cannot be fixed by rebuilding is assessed in `vex.openvex.json`, an
OpenVEX document grype reads before reporting. A statement names the
vulnerability, the component at the version assessed, and a status: a
`not_affected` statement with its justification drops the finding from the
Security tab, an `under_investigation` statement leaves it there and records
what is known. The statements are bound to the component version, so a
rebuild with a fixed component makes them moot rather than wrong. The current
file covers the Go runtime inside Raspberry Pi Connect, which only Raspberry
Pi can rebuild; the symbol-level check behind it was `govulncheck
-mode=binary` on the two Connect binaries.

Two findings were removed at the source instead: the virtual environments of
the bundled plugins no longer carry pip, which the build only needs to install
dsf-python and which nothing on the device uses, and the wireless and bluetooth firmware is
taken out of the image by `mp-net-static`, since the radios it serves are
switched off in firmware anyway.

grant fails the run for any package whose licence is outside `grant.yaml`.
The file holds the licence families accepted for the image, the entries from
the review of the first build, and the licences of the components that carry
no metadata of their own, the Duet stack and Raspberry Pi Connect among them.
A new licence therefore needs a decision before the image ships; the file
says how to record one. The grant version is pinned in the workflow, like
syft in the build; grype comes with the scan action at the version that
action ships.

What the licences oblige the image to tell its user is in one place on the
device: `0:/sys/LICENSES.txt`, readable in Duet Web Control next to the
printer configuration and replaced with every update. It comes from
`layer/mp-dsf.d/LICENSES.txt` with the image version filled in and the
paragraphs on replaced Duet firmware and on DuetSoftwareFramework packages
from a build of our own written from `firmware.list` and `packages.list`, so
a patched board firmware, control server or web interface is named together
with the release its modified source is published in. The file covers who licensed what, where
the corresponding source of the exact version is, the written offer for it,
how a modified image gets onto the machine, and the Broadcom and Raspberry
Pi notices the boot firmware requires to be reproduced. The post-build
assert refuses an image without it, or one that does not name every
replaced firmware file and package. Everything else in the file is static: a
new component, pin or source repository means editing it.

`.github/dependabot.yml` also lets Dependabot propose updates for the actions
the workflows use and for the commits of the submodules, the printer
configuration and the audit log. The component pins in `layer/mp-dsf.yaml` are
not something Dependabot can read and stay manual.

Both scanners run against the published SBOM, so any release can be checked
again later:

```
zstd -d filesystem-<version>.sbom.zst -o filesystem.spdx.json
grype sbom:filesystem.spdx.json
grant check -c meltingplot/grant.yaml filesystem.spdx.json
```

### Versions and prereleases

Everything the image contains is pinned: the DuetSoftwareFramework version, the
release of every bundled plugin and its checksum, the dsf-python version, the
commit of the
printer configuration, any Duet firmware file a build of our own replaces,
and any DuetSoftwareFramework package that comes from a build of our own,
Duet Web Control included. A
prerelease of any of them is allowed while the image
itself is a prerelease, and refused once it is not, so a customer image can
never quietly contain a release candidate. The check runs before the build
starts; see `hooks/prebuild05-mp-release-gate`.

Only published release assets are used. If a component has no release for the
Duet Web Control generation this image targets, the build stops rather than
falling back to something built locally.

Current pins are the defaults in `layer/mp-dsf.yaml`.

### Replacing a Duet firmware file

The Duet firmware comes from the `reprapfirmware` package of the archive at
`dsf.rrf_version`, one file per board type below `/opt/dsf/sd/firmware`. A
build published separately, say a patched TOOL1LC firmware, is listed in
`layer/mp-dsf.d/firmware.list`:

```
Duet3Firmware_TOOL1LC.bin sha256:<checksum> https://<where the build is published>
```

The build fetches the file, checks it against the pin, sets the packaged copy
aside with `dpkg-divert` and puts the published build under the packaged name.
That name is the only one that works: RepRapFirmware derives it from the type
of the board it flashes and `M997` takes no path. The directory is part of the
read-only root and outside the slot-shared paths, so an image is the only way
such a file reaches a printer; an upload through Duet Web Control fails. A
line that names a file the package does not deliver, a location that is not
`https`, or a build that does not match its checksum stops the build. There is
no local path and no fallback. What was replaced is recorded in
`release.json`, and `dpkg-divert --list` shows it on the device.

On the device nothing changes: `mp-dsf-firmware` flashes every board, the
mainboard and the expansion boards alike, whose reported version differs from
the version string inside its file. A patched build therefore needs a version
string of its own, such as `3.7.0-rc.1+mp1`, or the boards keep the firmware
they have and only a manual `M997 B<address>` puts it on. The same comparison
puts the packaged firmware back once the line is removed again.

### Installing a DuetSoftwareFramework build of our own

The DSF packages form one generation. `duetcontrolserver` needs
`duetruntime` at exactly its own version, `duetpluginservice` needs
`duetcontrolserver` at exactly its own version, the `duetsoftwareframework`
meta package needs all of them at that version, and the programs check each
other's version again when they connect. A modified DuetControlServer is
therefore never a single package: the whole set the fork builds is installed
in place of the archive's set. It is listed in `layer/mp-dsf.d/packages.list`,
one line per package:

```
duetsoftwareframework sha256:<checksum> https://<where the .deb is published>
duetcontrolserver     sha256:<checksum> https://...
duetwebserver         sha256:<checksum> https://...
duetpluginservice     sha256:<checksum> https://...
duettools             sha256:<checksum> https://...
duetruntime           sha256:<checksum> https://...
duetwebcontrol        sha256:<checksum> https://...
```

The artefacts are the `.deb` files that the upstream packaging in the fork
builds from the modified source, what Duet3D would have put in its archive:

```bash
# in the fork, on the branch of the pinned generation (v3.7-dev for 3.7.1-rc.1)
# Directory.Build.props: <Version>3.7.1-rc.1+mp.5</Version>
# pkg/dwc-version:       v3.7.1-rc.1+mp.2
pkg/build.sh --target-arch=aarch64 --packages=progs,dwc,meta deb
```

The build fetches every listed package, checks it against the pin, and
installs the set in one apt transaction together with what the archive
still provides: `duetsd` and `reprapfirmware`, which the build's meta package
pins to the archive's versions, and any package of the generation the list
leaves out, at `dsf.version`. apt checks the
exact-version chain over all of them, so a set that does not close, say a
build without its meta package, stops the build instead of leaving a mixed
installation. dpkg, the SBOM, `M122` and Duet Web Control then all report
the build's version.

The build has to be of the pinned generation and carry a version of the form
`<dsf.version>+<suffix>`, `3.7.0~rc.2+mp.1` for a modified `3.7.0~rc.2`. The
suffix is what tells it apart from the archive's package; a package that
keeps the archive's version is the archive's package and is left out of the
list. A line that names a package outside the generation, a location that is
not `https`, a build of a different package, architecture or version, or a
list without the meta package stops the build. There is no local path and no
fallback. `release.json` records what came from the build, and
`0:/sys/LICENSES.txt` names each package with its version and the release
its modified source is published in.

A board firmware file is not part of this: it belongs to `reprapfirmware`,
which is versioned separately, and goes through `firmware.list`.

`reprapfirmware` is installed at `dsf.rrf_version`, which normally equals
`dsf.version`. Duet3D publishes the control software and the firmware of a
version together. A build of our own can run ahead of that, when the fork has
merged an upstream version that Duet3D has not released yet. Its meta package
then has to accept the firmware of the last published version, which
`pkg/firmware-version` in the fork names, and `dsf.rrf_version` is set to the
same version. A meta package that does not accept `dsf.rrf_version`, or an
archive without that version, stops the build.

### Duet Web Control from our fork

The web interface is the one from
[Meltingplot/DuetWebControl](https://github.com/Meltingplot/DuetWebControl):
the upstream code of the pinned generation plus our changes, among them the
CHX 350 operator interface and a free-space warning that looks at the
virtual SD card instead of the read-only root. It reaches the image as the
`duetwebcontrol` package of the DuetSoftwareFramework build of our own, like
any other package of that build.

The upstream packaging builds `duetwebcontrol` from a checkout of Duet Web
Control and pins it in the meta package to the version in its
`package.json`. The fork's packaging clones our Duet Web Control at the tag
that `pkg/dwc-version` in the fork names and stops when the `package.json`
there carries a different version, so a DSF release carries a known Duet Web
Control, and its release notes list the Duet Web Control changes it brings.
The version of our Duet Web Control is that of the generation plus a suffix,
`3.7.0+mp.1` for DSF `3.7.0`, which is what it shows as its version and what
the package carries; a prerelease such as `3.7.0-rc.2+mp.7` is packaged as
`3.7.0~rc.2+mp.7`. A change to the web
interface therefore means a release of the fork of Duet Web Control (an
annotated tag `v<version>` on the branch of the generation) and then one of
the DuetSoftwareFramework fork with `pkg/dwc-version` set to that tag. The
Duet Web Control
release also carries the backend of the CHX 350 operator interface,
`CHX350-SBC.zip`, which `plugins.list` pins at the same version (see
Plugins).

`0:/sys/LICENSES.txt` names the release of Duet Web Control its source is
published in, and the post-build assert checks that `sd/www` holds the
version of the installed package.

## Commissioning a printer

The image is identical on every machine. What makes a device unique is written
to the boot partition when the medium is flashed.

1. Take `mp-duet-pi5-<version>.img.zst` from the release and check it against
   `SHA256SUMS`.
2. Write it to an SD card of at least 16 GB or to the NVMe drive, with
   Raspberry Pi Imager (*Use custom*) or:
   ```bash
   zstdcat mp-duet-pi5-<version>.img.zst | sudo dd of=/dev/sdX bs=4M conv=fsync
   ```
   Do not use the Imager's own customisation: it writes settings for Raspberry
   Pi OS, which this image does not read.
3. Mount the first partition, labelled `BOOTCONFIG`, and edit
   `meltingplot/identity.conf` on it. The image carries that file with every
   line commented out
   ([template](layer/mp-identity.d/customize.overlay/bootfs/meltingplot/identity.conf)):
   set the printer serial, the name the customer wants, and a Raspberry Pi
   Connect auth key for this device.
4. Fit the medium, connect the Duet mainboard and the printer network, power up.

The first boot stores the identity, signs in to Raspberry Pi Connect, removes
the auth key from the boot partition, grows the persistent partition to the
medium, seeds the machine-owned configuration and starts the control server.

Check afterwards: Duet Web Control answers on the printer address, `M115` and
`M122` reply, the device is listed in Connect, the Vigil page shows counters,
`/machine/CHX350/status` answers, and the Quality Assurance page shows the
plugin as idle.

### From the installer card

A machine whose Raspberry Pi 5 has an empty NVMe drive is commissioned from an
SD card, without a screen or keyboard and without taking the drive out:

1. Take `mp-duet-pi5-installer-<version>.img.zst` (`mp-hmi-pi5-installer-…`
   for the operator panel) from the release, check it against `SHA256SUMS` and
   write it to an SD card of at least 4 GB, as in step 2 above.
2. Edit `meltingplot/identity.conf` on the card's FAT partition (`bootfs`) as
   in step 3 above. The card checks it before it writes anything, and stops if
   the first boot would not accept a value.
3. Put the card into the Pi and power it up. The green LED flickers fast and
   evenly while the card works, about two minutes from power-up; taking the
   power away then does no harm, the next start from the card writes the
   drive again. At the end the LED stays on for some seconds while the
   bootloader is written, until the Pi restarts. Keep the power on then: a
   cut while the bootloader is written can leave a Pi that does not start at
   all, and only a bootloader recovery card from Raspberry Pi Imager brings
   it back.

The card then

- writes the image to the drive, reads it back and compares it with the
  checksum from the build;
- copies `identity.conf` to the drive's `BOOTCONFIG` partition, with a record
  of the installation in `meltingplot/installer.txt` next to it, and puts the
  blank file back on the card;
- updates the bootloader to the version the card was built with and sets
  `BOOT_ORDER=0xf416` (NVMe, then SD, then USB), `PSU_MAX_CURRENT=5000`,
  because both computers of a CHX350 hang on the printer's 5 V rail, which
  does not negotiate over USB-PD, and `PCIE_PROBE=1`, so the drive is also
  found on an M.2 adapter that is not HAT+. The rest of the bootloader
  configuration is kept;
- restarts. The Pi starts from the drive, and the first boot goes on as above.

The operator panel's card also uses the panel's display (layer
`mp-installer-screen` with the panel's hardware layer `mp-hmi-hw`). While the
card works, the screen shows full white, red, green and blue in turn, three
seconds each, so the panel can be checked for dead pixels and colour faults
during the installation, and for five seconds between those rounds the
installer's progress in a large console font. From the bootloader write on,
and when the card stops, the progress stays on the screen. The console is
turned with the panel (`mpscreen.rotation`, 180 in the CHX350).

The card can stay in the slot: with the drive first, the Pi only starts from
the card again if the drive does not boot. For the next machine, fill in
`identity.conf` on the card again.

A drive that already holds a partition table or a filesystem is left alone,
so a card put into a printer in use cannot erase it. To install over such a
drive anyway, set `overwrite_nvme=yes` in `meltingplot/installer.conf` on the
card. Everything on the drive is lost; the line is spent with that one
installation.

If the card stops, the red LED comes on and the green one blinks a number of
times, pauses and repeats, until power is removed. `meltingplot/installer.log`
on the card says why:

| Blinks | Meaning |
|---|---|
| 2 | no NVMe drive, or more than one |
| 3 | the drive is not empty, and `installer.conf` does not release it |
| 4 | `identity.conf` on the card is not usable |
| 5 | the card installed this drive already, yet the Pi started from the card again: the bootloader does not start the drive |
| 6 | anything else: a damaged card, a drive that does not read back what was written, a failed bootloader update |

The card keeps track of how far it got with a drive in
`meltingplot/installer.state`. Started again on a drive it began to write, it
writes it again without asking for `overwrite_nvme`; started again after it
wrote the drive but before the bootloader was updated, it finishes the
bootloader step. On a Pi 5 the bootloader is written at
once through flashrom where the kernel offers the EEPROM's SPI device, and
otherwise staged on the card and written on the next start from it; either way
the Pi ends up on the drive. The card installs its bootloader also over a newer
one, so every machine it commissions runs a known version; rpi-eeprom-update
still refuses a version too old for the board revision.

### The printer name

The name shown in Duet Web Control and on the PanelDue is also the Linux
hostname, because DuetControlServer refuses a machine name that disagrees with
it. It is set at commissioning. The customer can change it afterwards by
editing `sys/overrides/printer-name.g` in Duet Web Control, and the
administrator (see Access) with:

```bash
sudo mp-set-printer-name "Halle 2 links"
```

The name is machine-owned, so an update does not reset it. The device keeps
its original name in Raspberry Pi Connect, which is how Meltingplot finds a
machine again regardless of what the customer called it; the serial is also a
tag there and is recorded in `/persistent/common/etc/mp-identity`.

## Access

Two accounts log in, and only one of them can become root:

| Account | Logs in | May |
|---|---|---|
| `meltingplot` | through the Raspberry Pi Connect remote shell, and over SSH with a key from `keys/authorized_keys` | read the journal, and the firmware services Raspberry Pi OS opens to `video` |
| `mpadmin` | over SSH with a key from `keys/mpadmin.keys`, from the printer network only (on a prerelease of the HMI also from the customer network) | `sudo` without a password |

Raspberry Pi Connect runs as `meltingplot`, so its remote shell is that
account, reachable from wherever Connect is. That is why it holds no
privileges: no sudo, and none of the groups that reach past the control
server, such as `dsf`, which would let it change the printer's files and the
code of the bundled plugins, or `spi` and `gpio`, which reach the mainboard
directly. It is in `video`, as on Raspberry Pi OS, because Connect signs in
with the device identity in OTP, which the firmware hands out through
`/dev/vcio_crypto` to that group only. sudo is installed for the administrator; the rule upstream writes
for `meltingplot` (`device.user1sudo: passwd`) asks for a password the account
does not have and, with `/etc/shadow` on the read-only root, never can have.

The administrator logs in from the printer network, which on a CHX350 means
through the HMI:

```bash
ssh -J meltingplot@<HMI address> mpadmin@10.42.0.2
```

sshd lets `mpadmin` in from the network of `mpnet.address` only, and refuses
it from the machine's own address and the loopback, so a shell on the device,
a Connect remote shell included, cannot hop to it.

A prerelease of the HMI, a version with a suffix such as `0.1.0-rc.1` or a
development build, lets the administrator in from the customer network too,
so that a bench or the lab reaches the panel without the VLAN:

```bash
ssh mpadmin@<HMI address>
```

That is `mpadmin.prerelease_lan: y` in `config/hmi-pi5.yaml`. sshd still
refuses it over the loopback and from the panel's address in the printer
network; its address in the customer network is not known when the image is
built, and from there it is the hardware token holding the key that keeps a
shell on the panel out. A final image (`0.1.0`) ignores the setting and takes
the printer network only, which the post-build assert checks.

The keys that work are the ones in `keys/mpadmin.keys`, installed on the
read-only root: a key in the home directory or added on the device is not
accepted, and a key removed from the file stops working with the update that
carries the change. Only keys held on a hardware token (Nitrokey) go into that
file. The keys of `meltingplot`, by contrast, are in its home directory, which
lives on the persistent partition and which no update touches; a change to
`keys/authorized_keys` reaches a printer only when its medium is flashed.

What support used to do as root over the Connect shell goes like this now:

- A printer whose control server is down takes a deployment anyway once it
  has been unreachable for ten minutes (see What happens on the device).
- A rollback is the previous artefact deployed again through Connect, or a
  rollback by hand as the administrator.
- The printer name is changed in Duet Web Control, or by the administrator.

The post-build assert of `mp-admin` refuses an image in which `meltingplot`
could become root or belongs to a group that grants anything, or in which sshd
would let the administrator in from the machine itself, or, on a final image,
from outside the printer network.

## Audit log

Both computers keep a lasting record of every intervention in their software,
configuration and access, as the Machinery Regulation asks (Annex III 1.1.9).
The requirements, with the reasoning behind each, are in
[docs/meltingplot-audit-log.md in Meltingplot/mp-audit](https://github.com/Meltingplot/mp-audit/blob/main/docs/meltingplot-audit-log.md);
the numbers AL-nn and E01 to E23 below refer to it.

The service, the tool, their tests, the requirements and the phase plan are
developed in [Meltingplot/mp-audit](https://github.com/Meltingplot/mp-audit),
pinned here as the submodule `meltingplot/mp-audit`. The layer's
`customize.overlay` is a link to the submodule's `overlay/`, and a build stops if
the submodule is not checked out. The layer and its check of the partition's
capacity stay in this repository. The file `docs/meltingplot-audit-log.md` here
is only a pointer, because installed images and comments in this repository name
that path.

`mp-audit.service` (layer `mp-audit`) keeps the log on the partition `audit`
(1 GiB in layout gen4, 512M in gen3), which it mounts in its own namespace
only: `findmnt` in a shell shows nothing, `lsblk` shows the partition. gen4
ships it without a filesystem; the service formats it on its first start. Entries are lines of JSON,
each with the SHA-256 of the line before. Every 15 minutes of operating time,
and at once for the class state, an epoch is sealed: signed with a key of its
own (ECDSA P-256), which announces the key of the next epoch and is destroyed
right after. The hash of the first entry is the start hash; with it, anyone
can check the whole log without any secret, and nobody, root on the device
included, can alter a sealed epoch unnoticed. Budgets per class of event,
refilled with operating time rather than the system clock, keep a flood from
crowding out what matters: over the budget, events are counted in summaries
instead of written one by one.

```bash
mp-audit status                      # mode, start hash, budgets
mp-audit show                        # changes and summaries; --all for everything
mp-audit verify --start <start hash> # chain and seals, against the nameplate
mp-audit genesis                     # start hash and its fingerprint
```

The Connect account may read and check (group `adm`); only root records, and
`mp-audit reset --reason ...` as root is the one way to start a new log, which
archives the old one and names it in the new one's first entries (AL-17). A
computer still on layout gen1 or gen2 has no audit partition and no update can
add one: the service runs there too, writes to the journal only and says so at
every boot (E17), until the installer card moves it to gen4. From phase 2b on
such a computer refuses updates like one whose log cannot be written: a missing
partition is no exception, or removing it would switch the log off (decision
20). Every device is moved to gen4 before then. An exported log
is checked off the device with the same tool and `auditlog.py` next to it:
`mp-audit verify --start <hash> <files>`.

Recorded so far are the computer's own events: commissioning (E01), what the
installer card found on the drive (E18), a new image and the outcome of its
trial boot (E02), a boot that ended without a clean stop (E15), the system
clock set or synchronised (E16) and faults of the log itself (E17). The guards,
the logins, the state of the security relevant objects, the partner computer
and the export at the panel follow in the next steps of phase 2 (see the
[phase plan](https://github.com/Meltingplot/mp-audit/blob/main/docs/phase-plan.md)).

## Updating a fleet

1. Tag the repository `duet-pi5/v<version>`. The workflow builds the image and
   publishes a release; a version with a suffix becomes a prerelease. The
   release notes carry the commits since the previous release as the
   changelog, which the printer points its operator to after the update.
2. Register the artefact in the Raspberry Pi Connect dashboard under *Remote
   update > New deployment artefact*. The release notes list the form's
   fields in its order, each value in a block of its own to copy
   (`ci/connect-artefact.sh`): the name, the URI of
   `mp-duet-pi5-<version>.update.tar.zst` in the release, the manifest SHA-256
   (from `<bundle>.manifest.sha256sum`: the hash of `_manifest_.yaml` in the
   bundle, not of `manifest.zst`), and the SHA-256 of the whole archive (from
   `<bundle>.sha256sum`, the same as in `SHA256SUMS`). Leave *Allow
   deployment to older devices* ticked: a device checks the bundle with the
   `rpi-connect-ota` of the image it runs now, and one older than 2.0.0
   checks the whole archive. duet-pi5 images carry `rpi-connect-ota` 1.3.x up
   to 0.1.0-rc.90 and 2.0.0 or newer from rc.91 on; every hmi-pi5 image up to
   rc.18 carries 1.3.18. 1.3.18 cannot read a bundle with the manifest alone,
   so `connectota.bfmt` in `config/mp-base.yaml` packs both formats.
3. Deploy it to a device. Once the printer is idle, the device writes the
   bundle to the root filesystem it is not running from, restarts into it
   once, and keeps it if it comes up.

Roll out to a bench machine first, then to pilot customers.

When the printer configuration of a release changes `config.g` or the
globals, build it with the mainboard reset (step 5 below), in
`config/duet-pi5.yaml`:

```yaml
dsf:
  mainboard_reset_after_update: y
```

and take it out again for the next release that does not need it.
`release.json` records the setting under `components`.

To go back, deploy the previous artefact again. It stays registered.

### What happens on the device

1. The update connector from `rpi-connect-ota` runs only while the printer is
   idle or halted. `mp-ota-gate` checks once a minute what RepRapFirmware
   reports and stops the connector's service for anything else: a running,
   paused or cancelling print, a firmware update, or a control server that
   cannot be asked. A deployment created in Connect meanwhile stays pending
   there, for as long as the print takes. A halted mainboard runs nothing
   until it is reset, and our RepRapFirmware (since 3.7.0-mp.2) halts on every
   restart of the Pi (see step 4), so a printer left halted still takes the
   next update. The one exception is a printer that has been
   out of reach for ten minutes without a break, with a control server that
   does not answer or a mainboard it reports disconnected: no print runs
   without the control server, since RepRapFirmware gets every line of a job
   from it, and a deployment is the only way to replace a release that broke
   either, because the Connect shell cannot become root. The ten minutes are
   counted from the uptime, not the clock, which jumps once the machine
   reaches its time server.
2. Once the printer is idle the connector runs, picks the deployment up,
   streams the bundle into the other slot and restarts the machine at once.
   That is the packaged behaviour, and it cannot be changed: the connector's
   `AutoReboot=false` setting makes it ask the Connect daemon over D-Bus, the
   daemon does not implement the question, and a failed question counts as
   yes. This was found the hard way, with a print cut short by a restart.
   What the gate cannot cover is the minute between a print starting and its
   next check: an install that completes within that minute restarts the
   machine.
   While the connector reports an install in progress, the gate puts a
   message box titled *OTA Update* on the PanelDue and in Duet Web Control
   (`M291 S0`, no buttons) asking not to shut the machine down until the
   message is gone. The gate learns of the install on its next check, so the
   message can appear up to a minute after the download has started, and it
   takes it down again when an install ends without a restart. An operator can
   close the message, so it only tells. What keeps the self-test of the printer
   configuration from starting during the install, which would make the printer
   busy and stop the connector, is the global `ota_pending_until`, a deadline in
   the mainboard's uptime that the gate renews on every check and clears with
   the message. The gate first looks one minute after boot, because the
   connector asks for a pending deployment within seconds of its start. For the
   first five minutes, a control server that is not up yet does not stop the
   connector.
   While the bundle downloads, `mp-bundle-guard` compares its file name, which
   the connector writes to its state file, with the image the device runs.
   A release names its bundle `<image>-<version>.update.tar.zst`, and a
   Meltingplot bundle of another image (`mp-hmi-pi5-…` on a printer SBC,
   `mp-duet-pi5-…` on an operator panel) is stopped before anything restarts:
   the connector and the applicator writing the other slot stop, the
   connector's state goes back to idle, Connect shows the deployment as
   failed with the reason, and the connector runs again. A bundle named in
   any other way goes ahead, with a line in the journal, so that a change in
   where the bundles are kept cannot cut the devices off from updates. That
   is why `hooks/deploy20-mp-release` replaces the `ota-…` name rpi-image-gen
   gives the bundle: the guard would wave it through.
3. The bootloader starts the new slot once. If it does not come up, the next
   reset returns to the old one. If it comes up, the connector commits it
   within seconds of boot and reports the deployment as succeeded. That is the
   whole health check: Linux booted far enough to run the connector.
   Before that, and before anything touches the persistent partition,
   `mp-role-guard` checks that the image is meant for this computer: the
   role it was built for (`sbc` or `hmi`) against the role the device was
   commissioned as, which `mp-identity` keeps in
   `/persistent/common/etc/mp-identity`. Connect hands any bundle to any
   device, and the other computer's image would take this one off the
   network. On a mismatch the guard restarts at once, which returns to the
   old slot, so the connector never commits the new one and Connect shows
   the deployment as failed. Images before this guard do not check. A device
   with `mp-bundle-guard` stops them at the download; on a device without it,
   do not deploy a printer SBC release up to 0.1.0-rc.60 to an operator
   panel, nor the operator panel's 0.1.0-rc.1 to a printer SBC.
4. `mp-dsf-firmware` runs on every boot, waits for the printer to report
   idle, which RepRapFirmware does only once `config.g` is through (it reports
   *starting* until then, and `config.g` waits for every board), then for the
   slot to be committed, and then for the printer to stay idle for 10 s without
   a break, for up to 3 minutes, since a macro the printer configuration starts
   by itself makes it read *busy*. It then runs `DuetControlServer -u`, which
   flashes every Duet board whose firmware differs from the files under
   `/opt/dsf/sd/firmware`. Those files belong to the slot, so a rollback
   flashes the previous firmware back the same way. A mainboard it finds
   halted on the way to idle it resets once with `M999`. Our RepRapFirmware
   (since 3.7.0-mp.2) does an emergency stop when it loses an established
   connection to the control server, which every restart of the Pi does, and
   then refuses every code but status requests, `M112` and `M999` until it is
   reset; DuetControlServer connects to it as it is. After the reset it runs
   `config.g` like after any `M999`. A mainboard that halts again stays
   halted. Until the firmware is flashed,
   Duet Web Control shows a firmware mismatch warning. Waiting for the end of
   `config.g` matters because flashing takes a board off the CAN bus, and a
   `config.g` that cannot reach one of its boards ends in an emergency stop,
   which cancels the update. `DuetControlServer -u` returns while the
   mainboard is still restarting, so after a flash the script waits for
   RepRapFirmware to report a later start and to be idle again, and asks once
   more, up to three passes, until every board is up to date.
   The message box from before the restart does not survive it. On a
   boot the bootloader started as a tryboot, which is every boot that follows
   an update, `mp-dsf-firmware` puts the *OTA Update* notice up again as soon
   as the control server answers, and again after every reset of the
   mainboard during the firmware update, whenever no other message box is on
   display. On that boot it also holds the self-test back with
   `ota_pending_until`, renewed on every poll and before every flash because
   a reset clears it, and clears it when the firmware is settled or the script
   ends in any other way. A deadline nobody clears runs out after an hour. The
   short self-test, which only reads, then starts at the printer's next look,
   and the script waits up to five minutes for its result
   (`self_test_quick_outcome`), unless the printer starts a job or halts.
   Only then does it
   replace the notice with a message box saying the update to this version
   is complete and what the self-test found, with a link to the release
   page as the changelog (Duet Web Control renders the message as HTML), a
   Close button and no timeout (`M291 S1 T0`), so whoever next stands at the
   printer sees what happened. The
   version and the page come from `/etc/meltingplot/device.conf`, which the
   release workflow fills in; a local build names its development version and
   no page. When the printer does not become idle, the slot is not committed
   or the firmware cannot be brought up to date, a message box of the same
   kind says that the firmware update did not complete. Any other message
   box, such as a macro's dialog, is left alone.
5. An update restarts only the Pi. A mainboard that nothing flashes keeps
   running the `config.g` it read before the update, with its globals and
   triggers, while the files on the virtual SD card are already the new ones:
   a macro that reads a new global fails, and a trigger the new `config.g`
   sets up does not exist. An image built with
   `dsf.mainboard_reset_after_update: y` resets the mainboard with `M999` on
   the first boot after an update when every board was up to date at once,
   and waits for RepRapFirmware to come back idle before it puts up the
   message that the update is complete. A pass that flashed has reset the
   mainboard already, and so has the reset of a halted mainboard (step 4);
   otherwise a normal boot never resets it. The reset clears the
   homed state like any `M999`. If the printer is not idle at that point or
   does not come back idle, the message says that the firmware update did
   not complete.

The flash comes after the commit, so a firmware that fails to flash is not
undone by the bootloader. A Duet board keeps its bootloader, so it can be
recovered over USB, but not remotely. Committing only after a successful flash
is planned, see the project plan.

### Rolling back by hand

As the administrator (see Access), which takes a login from the printer
network; remotely, deploy the previous artefact again instead.

```bash
sudo sh -c 'rpi-slot-tryboot > /bootfs/autoboot.txt'
sudo reboot '0 tryboot'
```

This starts the other root filesystem once. Running the same command again
after it comes up makes the choice permanent. The persistent partition is not
touched either way, so the machine keeps its data; image-owned configuration
returns to the version that slot carries. The firmware follows on the next
boot after the commit, or right away with
`sudo systemctl start mp-dsf-firmware`.

## Plugins

Duet Web Control plugins can be installed as usual. Plugins that would run code
on the printer cannot: they install, but never start. A printer placed on the
market may only run software that is part of a released image, so the plugins
that do run are the ones the image brought, currently Vigil, the backend
of the CHX 350 operator interface and QualityAssurance.

The rule is enforced by an AppArmor profile
(`layer/mp-dsf.d/customize.overlay/etc/apparmor.d/opt.dsf.bin.DuetPluginService`)
and a systemd sandbox around the plugin service. Refusals show up as
`apparmor="DENIED"` in `journalctl -k`.

The profile decides by path: a bundled plugin may run the code below
`/opt/dsf/plugins/<id>`. That directory is on the persistent partition, so
the rule is only as good as the guarantee that nothing there can change.
`mp-dsf-seed` therefore mounts the image's own copy of each bundled plugin
over it at boot, read-only, from the read-only root, where no remount makes
it writable. An account in the `dsf` group cannot change the code, nor can
DuetControlServer installing an uploaded plugin of the same id over a
bundled one: that upload fails once it gets to the code, having removed the
manifest, and the plugin is back on the next boot. `findmnt
/opt/dsf/plugins/Vigil` shows the mount on the device. Only root can take it
down (see Access).

A final image also locks the policy once `apparmor.service` has loaded it
(`mp-apparmor-lock.service`): until the machine restarts, no profile can be
loaded, replaced or removed, by root neither, so a plugin the image did not
ship cannot be given the rules it would need to run. A prerelease leaves the
policy open, which is how a plugin is tried on a bench before it is released:
the administrator loads a widened profile into the kernel only, and the next
boot drops it again. That is all the lock takes from root. Root can still
take the read-only mounts down or run code outside the plugin service; on a
final image, what keeps that from happening is who holds an administrator
key. The post-build assert checks that a final image enables the lock and a
prerelease does not.

The bundled plugins are listed in `layer/mp-dsf.d/plugins.list`, one line per
plugin with its id, version, checksum and the published release asset:

```
Vigil 1.3.0-rc.3 sha256:<checksum> https://github.com/Meltingplot/dwc-vigil/releases/download/...
```

`bin/mp-dsf-plugins` does at build time what DuetSoftwareFramework would do on
installation, since the control server is not running then: it fetches each
asset, checks it against the pin, checks that the manifest carries the listed
id and version and targets the DSF generation of `dsf.version`, stages the
manifest and the SBC files in the seed skeleton, builds the plugin's Python
virtual environment with the pinned dsf-python at the path it will run from,
and precompiles the sources. The Debian packages a plugin names as
`sbcPackageDependencies` would be installed with apt by DuetSoftwareFramework,
which a read-only root cannot do; they are in the package list of
`layer/mp-dsf.yaml` instead, and the build stops when one of them is not
installed. A plugin that needs Python packages beyond dsf-python, or ships
firmware or SD card files, is refused, because the build would install it
incomplete. `mp-dsf-seed` puts a plugin in place on the first boot of an
image that carries a version the printer does not have yet, and keeps the
machine's data.

A plugin's web files, if it has any, go to `/opt/dsf/sd/www` with Duet Web
Control, and its id goes into the Duet Web Control factory defaults in
`sys/dwc-defaults.json`. That last file is what makes a fresh printer load the
plugin's web part: DWC keeps its own list of enabled plugins, and the SBC
autostart list in `plugins.txt` says nothing to it. The list replaces DWC's
built-in default, so it carries that default along, including the CHX 350
operator interface our Duet Web Control enables.

Adding a plugin therefore takes, besides its line in `plugins.list`:

- a block in the `dsf_plugin_py` profile that lets it read its own code and
  serve its endpoint sockets below `/run/dsf/<id>`, plus whatever else it
  reads or writes;
- a directory of its own on the virtual SD card, if it keeps data: `/opt/dsf/sd`
  is part of the read-only root, and only its slot-shared subdirectories are
  writable. The path goes into
  `layer/mp-dsf.d/customize.overlay/etc/rpi-image-gen/slot-shared.d/dsf.conf`,
  its mount point into `bin/mp-dsf-configure`, and into the list of the
  post-build assert that checks the image ships nothing there. Settings
  that depend on the machine can be seeded there from
  `layer/mp-dsf.d/skel/sd/<dir>`, once `mp-dsf-seed.service` waits for the
  mount (`RequiresMountsFor`), which the assert checks;
- its id in `layer/mp-dsf.d/skel/conf/plugins.txt`, if it is to start on its
  own. That file reaches a new printer only; DuetControlServer rewrites the
  device's copy whenever a plugin is started or stopped. A printer that gets
  a plugin through an update for the first time has it added by `mp-dsf-seed`,
  once, so a customer who stops it later keeps it stopped;
- the Debian packages of its `sbcPackageDependencies` in the package list of
  `layer/mp-dsf.yaml`;
- its licence in `layer/mp-dsf.d/LICENSES.txt`.

The post-build assert checks the read rule and the licence line of every
listed plugin, and refuses a profile rule or an autostart entry for a plugin
the image does not bundle: a read rule alone would let a plugin of that name,
installed later, run code.

The CHX 350 operator interface is built into our Duet Web Control and has an
SBC part of its own, the plugin `CHX350`: a small daemon that serves
`/machine/CHX350/{status,fileinfo,history,diagnostics}`, reading the slicer
settings from the end of a job file and the job history from the event log.
It is released with our Duet Web Control, as the asset `CHX350-SBC.zip` of
the same tag the `duetwebcontrol` package is built from, and carries the same
version. The two share that interface, so the post-build assert refuses a
pair whose versions differ. The plugin has no web files and no data of its
own, so it needs no entry in `dwc-defaults.json`: `CHX350` is in the default
list of our Duet Web Control already.

QualityAssurance records the process data of every print job: temperatures,
flows, events and the job context in a SQLite database below
`/opt/dsf/sd/QualityAssurance`, which the machine keeps across updates like
Vigil's counters. It reads the job files and everything in `0:/sys` (the macros
a job calls, the height map), deletes the CSVs of its own accelerometer
recordings in `0:/sys/accelerometer`, and ships a page for Duet Web Control.
Two of its settings depend on the machine, and without them it records
neither a timelapse nor accelerometer spectra: `timelapse.snapshotUrl`, the
camera of the operator panel at `http://10.42.0.1/snapshot`, and
`accelerometer.board`, the scanning Z probe at CAN address 60. The image seeds
both in `layer/mp-dsf.d/skel/sd/QualityAssurance/settings.json`. Like the
calibration files, a printer gets that file once, on the first boot of an
image that has the plugin, and a change made on the plugin's page stays; the
plugin takes its defaults for everything the file does not name.

Its timelapse takes the only two exceptions the plugin profile makes. At
every layer the plugin fetches a camera snapshot from the operator panel over
HTTP, and after the job it has ffmpeg encode the frames to AV1 and ffprobe
check the result. So the profile allows TCP connections, which AppArmor cannot
narrow to one address and therefore allows every bundled plugin, and it lets a
plugin start `/usr/bin/ffmpeg` and `/usr/bin/ffprobe`. Both inherit the plugin
profile (`ix`), so they reach nothing the plugin could not; a plugin the image
did not ship still cannot read its own code, let alone start them. The
post-build assert refuses any other exec rule in the plugin profile, and any
other form of these two.

Build with `-- IGconf_dsf_plugin_policy=complain` to collect what a plugin
needs first; never ship that.

## What is deliberately missing

- `duetpimanagementplugin`: it manages the network, the hostname and apt
  updates. All three are fleet-managed here, and none of them work on a
  read-only root.
- On-device apt upgrades: the root filesystem is read-only and the software
  bill of materials has to keep describing what is installed. Updates arrive as
  images.
- Firmware upload through Duet Web Control: the firmware belongs to the image
  and is flashed by `mp-dsf-firmware`, so a rollback puts the matching
  firmware back. A build that has to differ from the package goes through
  `firmware.list`, see above. Nothing in DSF itself flashes on a version mismatch;
  the `AutoUpdateFirmware` setting in `config.json` is not read by
  DuetControlServer 3.7.
- Wi-Fi and Bluetooth on the printer computer: it is wired to the operator
  panel on its own network segment.
