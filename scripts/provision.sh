#!/bin/sh
# Provision the live root filesystem: services, configuration, secrets.
#
# Runs once while the image is built, as root, inside the rootfs stage. There
# is no separate rootfs/ tree in the repository - everything the live system
# needs is either a script from scripts/ installed here, or a file written
# here.
set -eu

kernel=${KERNEL:-linux-lts}
trim_modules=${TRIM_MODULES:-1}
ts_args=${TS_ARGS:-}
flavor=${kernel#linux-}
kver=$(ls /lib/modules | head -n1)

# --- services ---------------------------------------------------------------
install -Dm755 /build/scripts/dropbox-net.initd       /etc/init.d/dropbox-net
install -Dm755 /build/scripts/dropbox-tailscale.initd /etc/init.d/dropbox-tailscale
install -Dm755 /build/scripts/dropbox-tailscale-up.sh /usr/local/sbin/dropbox-tailscale

# --- initramfs --------------------------------------------------------------
# Alpine's defaults plus cdrom (isofs): the root filesystem is the ISO9660
# medium itself and gets found by label after grub handed over to the kernel.
cat > /etc/mkinitfs/mkinitfs.conf <<'EOF'
features="ata base cdrom scsi usb virtio"
compression="zstd"
EOF

# --- kernel module autoload -------------------------------------------------
cat > /etc/modules <<'EOF'
# tailscaled needs a tun device
tun
EOF

# --- filesystems / mounts ---------------------------------------------------
cat > /etc/fstab <<'EOF'
proc		/proc		proc	defaults	0 0
sysfs		/sys		sysfs	defaults	0 0
devpts		/dev/pts	devpts	mode=0620,gid=5	0 0
tmpfs		/dev/shm	tmpfs	mode=1777,nosuid,nodev	0 0
tmpfs		/tmp		tmpfs	mode=1777,nosuid,nodev	0 0
EOF

# /etc/hostname is a bind mount while the image is being built (the runtime
# provides it), so it cannot be written here - mkiso.sh puts it into the medium
# instead. Drop the leftover of the base image so nothing stale survives.
rm -f /etc/hostname 2>/dev/null || :

# --- console ----------------------------------------------------------------
# Alpine's default without the getty farm: local console plus a serial console
# for headless boxes. root=... boots skip the initramfs patch that usually
# enables ttyS0, so it is enabled here - and it stays quiet when a box has no
# serial port instead of respawning in a loop.
cat > /etc/inittab <<'EOF'
# /etc/inittab

::sysinit:/sbin/openrc sysinit
::sysinit:/sbin/openrc boot
::wait:/sbin/openrc default

tty1::respawn:/sbin/getty 38400 tty1
ttyS0::respawn:/bin/sh -c '[ -c /dev/ttyS0 ] || exec sleep 86400; exec /sbin/getty -L 115200 ttyS0 vt100'

::ctrlaltdel:/sbin/reboot
::shutdown:/sbin/openrc shutdown
EOF

# Root may log in on the serial console.
grep -qx ttyS0 /etc/securetty 2>/dev/null || echo ttyS0 >> /etc/securetty

cat > /etc/motd <<'EOF'

  dropbox - a disposable jump host

  It enrols itself in the tailnet with the key baked into this medium and
  keeps retrying until it is online. Ingress is Tailscale SSH:

      ssh root@dropbox              interactive
      ssh -D 1080 root@dropbox      socks5, e.g. for proxychains
      ssh -L 8080:host:80 root@dropbox
      scp file root@dropbox:/root/

  Boot parameters (grub: 'e') override the baked-in settings:

      ts_authkey=tskey-auth-...   use a different key
      ts_hostname=dropbox-7       use a different tailnet name

  Everything else lives in RAM and is gone after a reboot.

EOF

# --- initramfs build --------------------------------------------------------
mkinitfs -o "/boot/initramfs-${flavor}" "${kver}"

# --- trim kernel modules ----------------------------------------------------
# A headless jump host does not need framebuffer, sound, wireless or
# infiniband drivers. Removed after the initramfs was built (it keeps the
# simpledrm it needs) - TRIM_MODULES=0 keeps the full set.
if [ "${trim_modules}" = 1 ]; then
	for d in drivers/gpu drivers/media drivers/infiniband \
	         drivers/net/wireless drivers/net/wimax drivers/staging \
	         sound; do
		rm -rf "/lib/modules/${kver}/kernel/${d}"
	done
	depmod -a "${kver}"
fi

# --- runlevels --------------------------------------------------------------
mkdir -p /etc/runlevels/sysinit /etc/runlevels/boot \
         /etc/runlevels/default /etc/runlevels/shutdown
for s in devfs dmesg mdev; do rc-update add "${s}" sysinit; done
for s in bootmisc hostname hwclock localmount modules root swap sysctl \
         syslog dropbox-net; do rc-update add "${s}" boot; done
rc-update add tailscale default
rc-update add dropbox-tailscale default
for s in killprocs mount-ro savecache; do rc-update add "${s}" shutdown; done

# --- tailnet ----------------------------------------------------------------
# The auth key comes in as a build secret, so it never shows up in a build
# argument or in the image history. It does end up on the medium, that is the
# point: the box enrols itself on boot.
install -d -m 0755 /etc/tailscale
install -d -m 0700 /var/lib/tailscale
install -m 0600 /run/secrets/authkey /etc/tailscale/authkey
printf '%s\n' "${ts_args}" > /etc/tailscale/args

# --- optional console password ----------------------------------------------
# Tailscale SSH is the normal way in, this is the fallback for when the medium
# is booted without a tailnet.
if [ -s /run/secrets/rootpw ]; then
	umask 077
	awk -F: -v hash="$(cat /run/secrets/rootpw)" '
		BEGIN { OFS = ":" }
		$1 == "root" { $2 = hash }
		{ print }
	' /etc/shadow > /etc/shadow.new
	mv /etc/shadow.new /etc/shadow
	chown root:shadow /etc/shadow
	chmod 0640 /etc/shadow
fi

# --- runtime directories ----------------------------------------------------
install -d -m 0755 /run /tmp /media

# The build scripts are not part of the live system.
rm -rf /build
