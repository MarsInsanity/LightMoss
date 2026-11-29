#!/bin/sh
# LightMoss post-build: runs on the target tree after every package is in.
set -eu

TARGET_DIR="$1"
EXT="${BR2_EXTERNAL_LIGHTMOSS_PATH:-$(cd "$(dirname "$0")/../.." && pwd)}"

# --- version --------------------------------------------------------------------
# LIGHTMOSS_VERSION from the environment (CI), else the git tag/commit, else the date.
VERSION="${LIGHTMOSS_VERSION:-$(git -C "$EXT" describe --tags --always --dirty 2>/dev/null || date +%Y%m%d)}"
echo "$VERSION" > "${BINARIES_DIR}/lightmoss-version"
# Where its releases are published, for the LightMoss Update app: CI passes its
# own repository, so a fork's builds update from the fork.
REPO="${LIGHTMOSS_REPO:-MarsInsanity/LightMoss}"

# --- os-release: what spruce and PortMaster read ------------------------------
# spruce's platform detection (helperFunctions.sh) recognises a dArkMoss base by
# OS_NAME="DARKMOSS" and takes its platform from SPRUCE_PLATFORM. spruce has no
# R36S platform; the G80CA is a G350 as far as it can tell (RK3326, 640x480, two
# sticks, the same odroidgo3-joypad and button codes, rk817 audio, 0-255
# backlight), so it runs spruce's G350 profile unchanged, as BobMoss does.
#
# OS_VERSION is 999.0.0 so spruce's Firmware Update never offers dArkMoss's G350
# payload, which would replace this system with one for another board.
# HW_DEVICE is PortMaster's: harbourmaster maps "R36S" to its 640x480 rk3326
# profile.
cat > "$TARGET_DIR/usr/lib/os-release" <<EOF
NAME="LightMoss"
ID=lightmoss
ID_LIKE=buildroot
VERSION_ID="$VERSION"
PRETTY_NAME="LightMoss $VERSION (R36S clone G80CA)"
HOME_URL="https://github.com/$REPO"
OS_NAME="DARKMOSS"
SPRUCE_PLATFORM="G350"
HW_DEVICE="R36S"
DARKMOSS_UNIT="r36sclone"
OS_VERSION="999.0.0"
LIGHTMOSS_VERSION="$VERSION"
LIGHTMOSS_REPO="$REPO"
EOF
ln -sf ../usr/lib/os-release "$TARGET_DIR/etc/os-release"

# --- the LightMoss apps (LightMoss Update, LightMoss Kernel) -----------------------
# spruce apps, kept here and put on the spruce card before spruce starts
# (usr/libexec/lightmoss/spruce-app), so the card always has the ones that
# know how this LightMoss updates and which kernels it has.
APPS="$TARGET_DIR/usr/share/lightmoss/spruce-app"
rm -rf "${APPS:?}"
PYTHON="${HOST_DIR:-}/bin/python3"
[ -x "$PYTHON" ] || PYTHON=python3
for app in LightMossUpdate:update LightMossKernel:kernel; do
	APP="$APPS/${app%%:*}"
	mkdir -p "$APP"
	cp "$EXT/board/r36s/spruce-app/${app%%:*}"/* "$APP/"
	"$PYTHON" "$EXT/board/r36s/make-app-icon.py" "$APP/icon.png" "${app##*:}"
done

# --- Debian library path ----------------------------------------------------------
# spruce's dArkMoss code and PortMaster (PYSDL2_DLL_PATH, LD_LIBRARY_PATH) look for
# the system libraries in Debian's multiarch directory.
ln -sfn . "$TARGET_DIR/usr/lib/aarch64-linux-gnu"

# --- MT7601U firmware -------------------------------------------------------------
# linux-firmware installs mediatek/mt7601u.bin; the 4.4 driver asks for mt7601u.bin.
if [ -e "$TARGET_DIR/usr/lib/firmware/mediatek/mt7601u.bin" ]; then
	ln -sf mediatek/mt7601u.bin "$TARGET_DIR/usr/lib/firmware/mt7601u.bin"
fi

# --- DNS: NetworkManager owns it --------------------------------------------------
ln -sf ../run/NetworkManager/resolv.conf "$TARGET_DIR/etc/resolv.conf"

# --- hostname: spruce's ---------------------------------------------------------------
# spruce names the device when it turns Wi-Fi on (Network Settings > Device name,
# with hostname(1)). No static /etc/hostname, which NetworkManager would put back
# and send with DHCP instead: systemd names the system "lightmoss" at boot (its
# fallback hostname, BR2_TARGET_GENERIC_HOSTNAME), NetworkManager leaves the name
# alone (hostname-mode=none, conf.d/10-lightmoss.conf) and nss-myhostname resolves
# whatever the name is now. As dArkMoss does it (spruceUI/dArkMoss 05cfb0c).
rm -f "$TARGET_DIR/etc/hostname"

# --- the spruce login ---------------------------------------------------------------
# Every spruce device offers the same SSH login, user "spruce" password
# "happygaming", root-equivalent, and spruce's Network Settings prints it. A uid 0
# account of its own name, with root's password hash.
if ! grep -q '^spruce:' "$TARGET_DIR/etc/passwd"; then
	echo 'spruce:x:0:0:spruce:/root:/bin/sh' >> "$TARGET_DIR/etc/passwd"
	ROOT_HASH="$(sed -n 's/^root:\([^:]*\):.*/\1/p' "$TARGET_DIR/etc/shadow")"
	echo "spruce:${ROOT_HASH}:::::::" >> "$TARGET_DIR/etc/shadow"
fi

# --- systemd generators: only the ones LightMoss has a use for -------------------
# Each runs as its own program before systemd starts any unit, on every boot.
# Kept: fstab (mounts), debug (systemd.mask= and friends on the kernel command
# line, for debugging). Gone: getty (tty1 is spruce's; no consoles), gpt-auto
# (the disks are MBR), ssh (SSH is dropbear's "ssh" unit), system-update (no
# offline updates), tpm2 (no TPM), run (no systemd.run= on the command line).
for g in getty gpt-auto ssh system-update tpm2 run; do
	rm -f "$TARGET_DIR/usr/lib/systemd/system-generators/systemd-$g-generator"
done

# --- SSH: dropbear as the "ssh" unit spruce toggles ---------------------------------
# board/r36s/rootfs-overlay ships ssh.service; buildroot's dropbear.service would
# be a second, always-on server.
rm -f "$TARGET_DIR/usr/lib/systemd/system/dropbear.service" \
	"$TARGET_DIR/etc/systemd/system/multi-user.target.wants/dropbear.service"
# /etc/dropbear must be real for -R to keep the host keys across boots.
if [ -L "$TARGET_DIR/etc/dropbear" ]; then
	rm -f "$TARGET_DIR/etc/dropbear"
fi
mkdir -p "$TARGET_DIR/etc/dropbear"
# scp/sftp: dropbear runs /usr/libexec/sftp-server; spruce ships one on the card.
mkdir -p "$TARGET_DIR/usr/libexec"
ln -sf /mnt/SDCARD/spruce/bin64/sftp-server "$TARGET_DIR/usr/libexec/sftp-server"

# --- persistent journal (capped in journald.conf.d) ---------------------------------
mkdir -p "$TARGET_DIR/var/log/journal"

# --- where spruce lives ---------------------------------------------------------------
mkdir -p "$TARGET_DIR/mnt/SDCARD" "$TARGET_DIR/boot"

# --- the Mali g29p1 blobs, byte for byte ----------------------------------------------
# rk3326-mali checks them when it installs them (the armhf one after its
# program-header fix); nothing after that may change them, buildroot's strip
# included (BR2_STRIP_EXCLUDE_DIRS). Fail the build rather than ship a blob
# that is not the one checked.
g29p1_check() {
	[ -e "$TARGET_DIR/$1" ] || return 0
	echo "$2  $TARGET_DIR/$1" | sha256sum -c --quiet - || {
		echo "post-build: $1 is not the checked g29p1 blob" >&2
		exit 1
	}
}
g29p1_check usr/lib/mali-g29p1/libmali-bifrost-g31-g29p1.so \
	9a931238bf5dd65d58e30bc92d6ab4e8417f858b5778dc2fb7fb6430dc7d3b83
g29p1_check usr/lib/arm-linux-gnueabihf/mali-g29p1/libmali-bifrost-g31-g29p1.so \
	92455f88319628cb4623564c6dadcc3024123e8ae245eea7e8e13721efa87595
