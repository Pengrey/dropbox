#!/bin/sh
# Keep this box enrolled in the tailnet and reachable, forever.
#
# Everything is decided by the auth key and the tailnet policy, not by flags:
# MagicDNS and route acceptance stay off so the dropbox keeps the resolver and
# the routes of the network it is dropped into, netfilter stays as tailscaled
# wants it (Tailscale SSH needs it).
#
# Supervised by openrc (supervise-daemon), so this script itself is also
# restarted if it ever dies. It retries on every failure: no network, control
# plane down, daemon restarted, key not yet valid, ...
set -u

log() {
	printf 'dropbox-tailscale: %s\n' "$*" >&2
	logger -t dropbox-tailscale -- "$*" 2>/dev/null || :
}

# Kernel cmdline wins over what was baked in at build time, so one medium can
# be reused with a different key or name:
#   ts_authkey=tskey-auth-... ts_hostname=dropbox-7
cmdline() {
	tr ' ' '\n' < /proc/cmdline | sed -n "s/^$1=//p" | tail -n1
}

key=$(cmdline ts_authkey)
[ -n "${key}" ] || key=$(cat /etc/tailscale/authkey 2>/dev/null || true)
host=$(cmdline ts_hostname)
[ -n "${host}" ] || host=$(cat /etc/tailscale/hostname 2>/dev/null || true)
[ -n "${host}" ] || host=dropbox
args=$(cat /etc/tailscale/args 2>/dev/null || true)

# the hostname from --hostname / the kernel cmdline wins over the baked-in one
hostname "${host}" 2>/dev/null || :
printf '%s\n' "${host}" > /etc/hostname 2>/dev/null || :

if [ -z "${key}" ]; then
	log "no auth key, not joining: use a key in /etc/tailscale/authkey or ts_authkey=... on the kernel cmdline"
	exec sleep infinity
fi

# The tailnet address only exists while the tunnel is up, so ssh access is
# granted by the tailnet policy and nothing else.
log "joining the tailnet as ${host}"

online() {
	tailscale status --json 2>/dev/null | grep -q '"BackendState": *"Running"'
}

daemon_up() {
	[ -S /run/tailscale/tailscaled.sock ]
}

network_up() {
	ip route show default 2>/dev/null | grep -q .
}

delay=10
while :; do
	if ! network_up; then
		log "no default route, retrying dhcp"
		rc-service dropbox-net restart >/dev/null 2>&1
	fi

	if ! daemon_up; then
		log "tailscaled is not running yet"
	elif online; then
		sleep 60
		continue
	else
		if tailscale up --authkey="${key}" --hostname="${host}" ${args}; then
			log "joined the tailnet as ${host} ($(tailscale ip -4 2>/dev/null | head -n1))"
			delay=10
		else
			log "join failed, retrying in ${delay}s"
		fi
	fi

	sleep "${delay}"
	# back off to 5 minutes, but keep trying forever
	[ "${delay}" -lt 300 ] && delay=$((delay * 2))
done
