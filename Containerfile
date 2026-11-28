ARG ALPINE_VERSION=3.24

FROM docker.io/library/alpine:${ALPINE_VERSION} AS rootfs

ARG KERNEL=linux-lts
ARG TRIM_MODULES=1
ARG TS_HOSTNAME=dropbox
ARG BOOT_DELAY=0
ARG TS_ARGS=
ARG SECRETS_STAMP=

RUN apk add --no-cache \
        alpine-base \
        ca-certificates \
        linux-firmware-none \
        ${KERNEL} \
        mkinitfs \
        tailscale \
        tailscale-openrc

COPY scripts/ /build/scripts/
RUN --mount=type=secret,id=authkey \
    --mount=type=secret,id=rootpw \
    KERNEL="${KERNEL}" \
    TRIM_MODULES="${TRIM_MODULES}" \
    TS_HOSTNAME="${TS_HOSTNAME}" \
    TS_ARGS="${TS_ARGS}" \
    SECRETS_STAMP="${SECRETS_STAMP}" \
    /build/scripts/provision.sh

FROM docker.io/library/alpine:${ALPINE_VERSION} AS iso

RUN apk add --no-cache dosfstools grub grub-efi mtools xorriso

ARG ISO_LABEL=DROPBOX
ARG KERNEL_FLAVOR=lts
ARG KERNEL_PARAMS=
ARG TS_HOSTNAME=dropbox
ARG BOOT_DELAY=0

COPY --from=rootfs / /isoroot
COPY scripts/mkiso.sh /build/scripts/mkiso.sh

RUN ISO_LABEL="${ISO_LABEL}" \
    KERNEL_FLAVOR="${KERNEL_FLAVOR}" \
    KERNEL_PARAMS="${KERNEL_PARAMS}" \
    TS_HOSTNAME="${TS_HOSTNAME}" \
    BOOT_DELAY="${BOOT_DELAY}" \
    /build/scripts/mkiso.sh

CMD ["/bin/sh"]
