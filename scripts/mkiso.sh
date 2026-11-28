#!/bin/sh
# Pack the live root filesystem into a UEFI-bootable ISO9660 image.
#
# Layout of the medium:
#
#   /                     the live root filesystem, mounted read-only at boot
#                         and shadowed by a tmpfs overlay
#   /boot/vmlinuz-*       kernel, loaded by grub straight from the medium
#   /boot/initramfs-*     initramfs, finds the medium again via root=LABEL=
#   /EFI/BOOT/BOOTX64.EFI grub standalone, config embedded
#
# The EFI system partition is appended as GPT partition 2 and also used as the
# El Torito boot image, so the same image boots from optical media and from a
# USB stick (dd if=dropbox.iso of=/dev/sdX).
set -eu

label=${ISO_LABEL:-DROPBOX}
hostname=${TS_HOSTNAME:-dropbox}
boot_delay=${BOOT_DELAY:-0}
flavor=${KERNEL_FLAVOR:-lts}
params=${KERNEL_PARAMS:-}
isoroot=/isoroot
out=/dropbox.iso
work=/build/work

install -d "${work}"

# The live hostname. It cannot be written while the image is built, /etc/hostname
# is a bind mount in every container.
printf '%s\n' "${hostname}" > "${isoroot}/etc/hostname"

# ------------------------------------------------------------------ grub ---
# systemd-boot would need the kernel inside the ESP. grub can read the ISO9660
# filesystem itself, so kernel and initramfs stay where they are.
cat > "${work}/grub.cfg" <<EOF
set timeout=${boot_delay}
set default=0

serial --unit=0 --speed=115200
terminal_input console serial
terminal_output console serial

search --no-floppy --label --set=root ${label}
linux /boot/vmlinuz-${flavor} ${params}
initrd /boot/initramfs-${flavor}
boot
EOF

grub-mkstandalone \
	-O x86_64-efi \
	-o "${work}/BOOTX64.EFI" \
	--modules="normal linux serial terminal echo test search search_label
	           search_fs_uuid part_gpt part_msdos fat iso9660 all_video gfxterm" \
	"boot/grub/grub.cfg=${work}/grub.cfg"

install -d -m 0755 "${isoroot}/EFI/BOOT"
install -m 0644 "${work}/BOOTX64.EFI" "${isoroot}/EFI/BOOT/BOOTX64.EFI"

# --------------------------------------------------- EFI system partition ---
efi="${work}/efiboot.img"
size=$(( ($(stat -c %s "${work}/BOOTX64.EFI") + 1024 * 1024) / 1024 + 1024 ))
rm -f "${efi}"
mkfs.fat -C -n DROPBOX_EFI "${efi}" "${size}" >/dev/null
mmd -i "${efi}" ::/EFI ::/EFI/BOOT
mcopy -i "${efi}" "${work}/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI

# ------------------------------------------------------------------- iso ---
# -rational-rock keeps ownership, permissions and symlinks: what we copy from
# the container filesystem is what the live system sees.
rm -f "${out}"
xorriso -as mkisofs \
	-iso-level 3 \
	-full-iso9660-filenames \
	-joliet \
	-joliet-long \
	-rational-rock \
	-volid "${label}" \
	-appid "dropbox" \
	-publisher "dropbox" \
	-preparer "prepared by dropbox" \
	-partition_offset 16 \
	-append_partition 2 C12A7328-F81F-11D2-BA4B-00A0C93EC93B "${efi}" \
	-appended_part_as_gpt \
	-eltorito-alt-boot \
	-e '--interval:appended_partition_2:all::' \
	-no-emul-boot \
	-eltorito-catalog EFI/boot.cat \
	-output "${out}" \
	"${isoroot}"

du -h "${out}"
