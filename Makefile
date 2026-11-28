SHELL := /bin/sh
.DEFAULT_GOAL := iso

BUILD_SH ?= ./scripts/build.sh
ARGS     ?=
OUT      ?= bin/dropbox.iso

# Passed through, so both `make VAR=value` and the environment work.
export TS_AUTHKEY TS_AUTHKEY_FILE TS_HOSTNAME TS_ARGS ROOT_PASSWORD
export ALPINE_VERSION KERNEL TRIM_MODULES IMAGE LABEL BUILD_DIR OVERLAY_SIZE

# Logger
define log_info
	echo -e "[\033[0;33m*\033[0m] $(1)"
endef

define log_step
	echo -e "    [\033[0;34m>\033[0m] $(1)"
endef

define log_warn
	echo -e "[\033[0;31m!\033[0m] $(1)"
endef

define log_success
	echo -e "[\033[0;32m+\033[0m] Done"
endef

all: build

build: iso

iso:
	@ $(call log_info,Assembling $(OUT))

	@ $(call log_step,staging build inputs)
	@ $(BUILD_SH) --quiet stage $(ARGS)

	@ $(call log_step,building the live root filesystem and the medium)
	@ $(BUILD_SH) --quiet iso $(ARGS)

	@ $(call log_step,extracting the medium)
	@ $(BUILD_SH) --quiet extract $(ARGS)

	@ $(call log_step,$$(du -h $(OUT) | cut -f1) $(OUT))
	@ $(call log_success)

image:
	@ $(call log_info,Building localhost/dropbox:rootfs)
	@ $(BUILD_SH) --quiet image $(ARGS)
	@ $(call log_success)

test run:
	@ $(call log_info,Booting $(OUT))
	@ $(BUILD_SH) --quiet run

clean:
	@ $(call log_info,Cleaning build artifacts)
	@ $(BUILD_SH) --quiet clean
	@ $(call log_success)

distclean:
	@ $(call log_info,Cleaning build artifacts and images)
	@ $(BUILD_SH) --quiet distclean
	@ $(call log_success)

help:
	@ $(BUILD_SH) --help

.PHONY: all build iso image test run clean distclean help
