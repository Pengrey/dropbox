#!/bin/sh
# dropbox - build a minimal Alpine live ISO that enrols itself in a tailnet
# and can then be used as a jump host.
#
#   scripts/build.sh [build] [options]   build the medium (default)
#   scripts/build.sh stage               only stage the build inputs
#   scripts/build.sh iso                 only build the medium image
#   scripts/build.sh extract             only extract bin/dropbox.iso from it
#   scripts/build.sh image [options]     only the live root filesystem image
#   scripts/build.sh run                 boot bin/dropbox.iso in qemu
#   scripts/build.sh clean               remove build/ and the image
#   scripts/build.sh distclean           ... and the container images
#
# The auth key is the one and only secret. It is handed to the build as a
# podman build secret, never as an argument, and it ends up on the medium on
# purpose - so use a dedicated, tagged, ideally ephemeral key and rotate it.
#
# Everything happens inside podman; the build host needs nothing but podman.
set -eu

# --- defaults ---------------------------------------------------------------
alpine_version=${ALPINE_VERSION:-3.24}
kernel=${KERNEL:-linux-lts}
trim_modules=${TRIM_MODULES:-1}
image=${IMAGE:-localhost/dropbox}
label=${LABEL:-DROPBOX}
out=${OUT:-bin/dropbox.iso}
build_dir=${BUILD_DIR:-build}
overlay_size=${OVERLAY_SIZE:-2G}
display=${QEMU_DISPLAY:-none}
boot_delay=${BOOT_DELAY:-0}
verbose=0
authkey=${TS_AUTHKEY:-}
authkey_file=${TS_AUTHKEY_FILE:-keys/authkey}
hostname=${TS_HOSTNAME:-dropbox}
ts_args=${TS_ARGS:-"--ssh --accept-dns=false"}
root_password=${ROOT_PASSWORD:-}
quiet=
command=build

# --- output -----------------------------------------------------------------
if [ -t 1 ]; then
	c_info=$(printf '\033[0;33m'); c_step=$(printf '\033[0;34m')
	c_err=$(printf '\033[0;31m'); c_ok=$(printf '\033[0;32m'); c_off=$(printf '\033[0m')
else
	c_info=; c_step=; c_err=; c_ok=; c_off=
fi

info() { printf '%s[*]%s %s\n' "${c_info}" "${c_off}" "$*"; }
step() { printf '    %s>%s %s\n' "${c_step}" "${c_off}" "$*"; }
warn() { printf '%s[!]%s %s\n' "${c_err}" "${c_off}" "$*" >&2; }
done_() { printf '%s[+]%s Done\n' "${c_ok}" "${c_off}"; }
die() { warn "$*"; exit 1; }

usage() {
	cat <<EOF
usage: scripts/build.sh [command] [options]

commands
  build (default)   build ${out}
  stage             stage the build inputs into ${build_dir}/
  iso               build the medium image (${image}:iso)
  extract           extract ${out} from ${image}:iso
  image             build only the live root filesystem image
  run               boot ${out} in qemu (needs qemu-system-x86_64 + OVMF)
  clean             remove ${build_dir}/ and ${out}
  distclean         ... and the container images

options
  -k, --authkey KEY         pre-authorized tailnet key, '-' reads stdin
  -K, --authkey-file FILE   file holding the key (default ${authkey_file})
  -H, --hostname NAME       tailnet name of the node (default ${hostname})
  -a, --ts-args ARGS        tailscale up arguments (default: see below)
      --alpine VERSION      alpine base image (default ${alpine_version})
      --kernel FLAVOUR      linux-lts or linux-virt (default ${kernel})
      --label LABEL         iso volume label (default ${label})
  -o, --out FILE            output image (default ${out})
      --overlay-size SIZE   tmpfs overlay size (default ${overlay_size})
      --display DISPLAY     qemu display, e.g. gtk or sdl for recording
                            (default ${display} = serial console on stdio)
      --boot-delay SECONDS  grub menu timeout, 0 boots immediately
                            (default ${boot_delay}, handy to edit the cmdline)
      --root-password PASS  optional console password
      --no-trim             keep the full kernel module set
  -v, --verbose             show the full podman/xorriso output
  -q, --quiet               no step output (podman still talks)
  -h, --help                this

The node joins with:
  tailscale up --authkey=... --hostname=${hostname} ${ts_args}

and keeps retrying forever, so it survives the control plane being down at
boot, a network that comes up late, or tailscaled being restarted. It is
reachable over Tailscale SSH only, so the tailnet policy needs an ssh rule for
it, for example:

  { "action": "accept",
    "src":    ["autogroup:member"],
    "dst":    ["tag:dropbox"],
    "users":  ["root"] }

Create the auth key as reusable + ephemeral (and tagged tag:dropbox) so nodes
from earlier boots disappear instead of piling up. No ssh keys are involved.

Environment: TS_AUTHKEY, TS_AUTHKEY_FILE, TS_HOSTNAME, TS_ARGS, ALPINE_VERSION,
KERNEL, TRIM_MODULES, IMAGE, LABEL, OUT, BUILD_DIR, OVERLAY_SIZE, ROOT_PASSWORD,
QEMU_DISPLAY, BOOT_DELAY.
EOF
}

# --- arguments --------------------------------------------------------------
while [ $# -gt 0 ]; do
	case $1 in
	build|stage|iso|extract|image|run|clean|distclean|help)
		command=$1; shift ;;
	-k|--authkey)       authkey=${2?}; shift 2 ;;
	-K|--authkey-file)  authkey_file=${2?}; shift 2 ;;
	-H|--hostname)      hostname=${2?}; shift 2 ;;
	-a|--ts-args)       ts_args=${2?}; shift 2 ;;
	--alpine)           alpine_version=${2?}; shift 2 ;;
	--kernel)           kernel=${2?}; shift 2 ;;
	--label)            label=${2?}; shift 2 ;;
	-o|--out)           out=${2?}; shift 2 ;;
	--overlay-size)     overlay_size=${2?}; shift 2 ;;
	--display)          display=${2?}; shift 2 ;;
	--boot-delay)       boot_delay=${2?}; shift 2 ;;
	--root-password)    root_password=${2?}; shift 2 ;;
	--no-trim)          trim_modules=0; shift ;;
	-q|--quiet)         quiet=1; shift ;;
	-v|--verbose)       verbose=1; shift ;;
	-h|--help)          usage; exit 0 ;;
	*)                  die "unknown option: $1 (try --help)" ;;
	esac
done

if [ -n "${quiet}" ]; then
	info() { :; }
	step() { :; }
	done_() { :; }
fi

flavour=${kernel#linux-}
secrets="${build_dir}/secrets"

# --- helpers ----------------------------------------------------------------
stage_inputs() {
	step "staging build inputs"
	mkdir -p "${secrets}" "${build_dir}/work"
	umask 077
	if [ -n "${authkey}" ]; then
		[ "${authkey}" = - ] && IFS= read -r authkey
		printf '%s\n' "${authkey}" > "${secrets}/authkey"
	elif [ -f "${authkey_file}" ]; then
		cp "${authkey_file}" "${secrets}/authkey"
	else
		: > "${secrets}/authkey"
	fi

	if [ -n "${root_password}" ]; then
		command -v openssl >/dev/null 2>&1 ||
			die "--root-password needs openssl on the build host"
		openssl passwd -6 "${root_password}" > "${secrets}/rootpw"
	else
		: > "${secrets}/rootpw"
	fi
	umask 022


	if [ ! -s "${secrets}/authkey" ]; then
		warn "no auth key: the medium will only enrol when booted with ts_authkey=..."
	fi
}

# RUN --mount=type=secret is cached like any other step, so a changed key or
# password would silently keep the old layer. Stamp the secrets into an
# otherwise unused build argument to invalidate it. It is a hash of material
# that is on the medium anyway.
secret_stamp() {
	cat "${secrets}/authkey" "${secrets}/rootpw" 2>/dev/null | sha256sum | cut -c1-16
}

# The build is chatty (apk, mkinitfs, xorriso). Keep it in build/build.log and
# only show anything when it fails - --verbose streams it instead.
podman_build() {
	target=$1 tag=$2
	log="${build_dir}/build-${target}.log"
	shift 2

	if [ "${verbose}" = 1 ]; then
		podman_build_run "${target}" "${tag}" "$@"
		return
	fi

	step "log: ${log}"
	if ! podman_build_run "${target}" "${tag}" "$@" >"${log}" 2>&1; then
		warn "build failed, last 25 lines of ${log}:"
		tail -n 25 "${log}" | sed 's/^/    /' >&2
		die "full log: ${log} (or re-run with --verbose)"
	fi
}

podman_build_run() {
	target=$1 tag=$2
	shift 2
	podman build \
		--build-arg "SECRETS_STAMP=$(secret_stamp)" \
		--build-arg "ALPINE_VERSION=${alpine_version}" \
		--build-arg "KERNEL=${kernel}" \
		--build-arg "TRIM_MODULES=${trim_modules}" \
		--build-arg "TS_HOSTNAME=${hostname}" \
		--build-arg "TS_ARGS=${ts_args}" \
		--build-arg "ISO_LABEL=${label}" \
		--build-arg "KERNEL_FLAVOR=${flavour}" \
		--build-arg "BOOT_DELAY=${boot_delay}" \
		--build-arg "KERNEL_PARAMS=root=LABEL=${label} rootfstype=iso9660 overlaytmpfs=yes overlaytmpfsflags=size=${overlay_size} modules=isofs console=tty0 console=ttyS0,115200 quiet" \
		--secret "id=authkey,src=${secrets}/authkey" \
		--secret "id=rootpw,src=${secrets}/rootpw" \
		--target "${target}" \
		--tag "${tag}" \
		--file Containerfile \
		"$@" \
		.
}

# --- commands ---------------------------------------------------------------
cmd_stage() {
	info "Assembling ${out} (alpine ${alpine_version}, ${kernel})"
	stage_inputs
	mkdir -p "$(dirname "${out}")"
}

cmd_iso() {
	step "building live root filesystem and medium"
	podman_build iso "${image}:iso"
}

cmd_extract() {
	step "extracting the medium"
	mkdir -p "$(dirname "${out}")"
	podman rm -f dropbox-extract >/dev/null 2>&1 || true
	podman create --name dropbox-extract "${image}:iso" >/dev/null
	podman cp dropbox-extract:/dropbox.iso "${out}"
	podman rm -f dropbox-extract >/dev/null
}

cmd_build() {
	cmd_stage
	cmd_iso
	cmd_extract
	done_
}

cmd_image() {
	info "Building ${image}:rootfs"
	cmd_stage
	podman_build rootfs "${image}:rootfs"
	done_
}

cmd_run() {
	[ -f "${out}" ] || die "${out} not found, build it first"
	firmware=$(ls /usr/share/OVMF/x64/OVMF_CODE.4m.fd \
		/usr/share/OVMF/OVMF_CODE.4m.fd \
		/usr/share/OVMF/OVMF_CODE.fd \
		/usr/share/edk2/x64/OVMF_CODE.4m.fd \
		/usr/share/edk2/ovmf/OVMF_CODE.fd 2>/dev/null | head -n1)
	[ -n "${firmware}" ] || die "no OVMF firmware found"

	if [ "${display}" = none ]; then
		output=-nographic
	else
		# window on the host, kernel/console output still captured
		output="-display ${display} -device virtio-vga -serial file:${build_dir}/serial.log"
		info "serial console goes to ${build_dir}/serial.log"
	fi

	info "Booting ${out}"
	# shellcheck disable=SC2086
	qemu-system-x86_64 -enable-kvm -cpu host -m 4G -smp 4 \
		-drive "if=pflash,format=raw,readonly=on,file=${firmware}" \
		-drive "file=${out},format=raw,if=virtio,readonly=on" \
		-nic user,model=virtio-net-pci \
		${output}
}

cmd_clean() {
	info "Cleaning build artifacts"
	rm -rf "${build_dir}" "${out}"
	done_
}

cmd_distclean() {
	cmd_clean
	info "Removing container images"
	podman rmi -f "${image}:iso" "${image}:rootfs" >/dev/null 2>&1 || true
	done_
}

case ${command} in
build)     cmd_build ;;
stage)     cmd_stage ;;
iso)       cmd_iso ;;
extract)   cmd_extract ;;
image)     cmd_image ;;
run)       cmd_run ;;
clean)     cmd_clean ;;
distclean) cmd_distclean ;;
help|--help|-h) usage ;;
*)         die "unknown command: ${command} (try --help)" ;;
esac
