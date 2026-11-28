# dropbox

A minimal live image builder that enrols itself in a tailnet on boot.

## Building

Before building an image, first aquire the API key to enrol the box into your tailnet by going [Tailscale Panel](https://console.tailscale.com/admin/machines) > Settings > Keys > Generate auth key… 

```
make TS_AUTHKEY=tskey-auth-...     # builds iso to bin/dropbox.iso
make test                          # boot it in qemu for testing
```

## Using

After booting, you can just run the usual commands while offsetting the auth to tailscale:
```bash
# Interactive session
ssh root@dropbox
# Network proxying (socks5 and port forward)
ssh -D 1080 root@dropbox
ssh -L 8080:host:80 root@dropbox
# File copying and hosting
scp file root@dropbox:/root/
```

## References

- https://pentest.party/posts/2026/building-vm-images-with-podman/
