# Roaming SSH

Setting up and using SSH clients whose shells survive network changes. The
design is in [specs/roaming.md](specs/roaming.md) (RST/1, with the Swiftty
integration in its Appendix A and pairing in §15); the modules are listed in
[architecture.md](architecture.md#roaming-targets).

The Mac owns the PTY and the authoritative Swiftty terminal, and clients
receive complete current screens over QUIC instead of a byte log. There is no
speculative echo; typing latency is ordinary remote echo.

## Host setup

The durable gateway serves remote clients when config.jsonc has a `roaming`
section ([configuration.md](configuration.md#roaming),
[specs/attention.md §1](specs/attention.md)); without one, or when the file
cannot be read, roaming is off and native control is unaffected. The gateway
and `swifttyd` select the file as the app does, minus `--config`:
`$SWIFTTY_CONFIG`, else `${XDG_CONFIG_HOME:-~/.config}/swiftty/config.jsonc`.
launchd starts the gateway without your shell's environment, so a custom
`XDG_CONFIG_HOME` must also be set with `launchctl setenv`. The gateway reads
the section at launch only: restart it after a change (`launchctl kickstart -k
gui/$(id -u)/com.chr33s.swiftty.swiftmux-gateway`; sessions survive).

`Scripts/install.sh --roaming [--host H] [--bind A] [--port N]` writes the
section (`swiftty --configure-roaming`, through the typed editor; given options
replace only their values) and installs the signed bootstrap helper at
`/usr/local/libexec/swifttyd` (`swifttyd status` checks it). The host's keys and
control socket stay in `~/Library/Application Support/SwiftMux/roaming`, never
in config.jsonc. Enable Remote Login yourself. A workspace the Mac app (or an
editor terminal) controls opens on your device as an observer: you see it
live, and typing asks to take control
([specs/roaming.md §7.7](specs/roaming.md)). Older clients are refused
(`writerBusy`) unless they resume with `takeover`.

To allow incoming connections to the installed `swiftmux-gateway` through the
macOS firewall, run `Scripts/install.sh --roaming --configure-firewall`.
This uses `sudo` to add and unblock the installed gateway, verifies its exception,
and reapplies it on repeat installs. The exception covers the executable,
rather than a single UDP port. Setup reports whether the firewall is disabled
or **Block all incoming connections** overrides the exception; global firewall
settings stay unchanged. Other firewalls, routers and managed network policies
may still need to allow the configured roaming UDP port. A configured exception
does not verify reachability from another device. Without `--configure-firewall`,
setup leaves firewall policy unchanged.

## swroam

From any terminal, `swroam [-i KEY] [user@]host` bootstraps over SSH and then
follows the session over QUIC through network changes and sleep, like mosh,
but drawing the host's authoritative screen with no local prediction. It
accepts OpenSSH Ed25519 keys (default `~/.ssh/id_ed25519`, passphrase
prompted) or a password, and asks once about an unknown host key before
raw mode; reconnects never prompt. Trusted keys live in
`~/Library/Application Support/swroam/known_hosts.json`. In the session,
Ctrl-^ `.` detaches (printing the `swroam -r ID host` to resume), Ctrl-^ `k`
terminates the shell, and Ctrl-^ Ctrl-^ sends Ctrl-^.

## Connecting a device

[specs/roaming.md §15](specs/roaming.md) covers pairing: on the host Mac,
**Terminal Service › Connect a Device…**; on the iPhone or iPad,
**Settings › Connect to Mac**, and on another Mac the same item in the Remote
Hosts window's Settings (Nearby Macs or a pasted code; Macs do not scan). SSH
and roaming use separate addresses, and clients bootstrap over SSH before
attaching to the pinned QUIC endpoint
([specs/attention.md §1.2, §1.8](specs/attention.md)). Building the client
apps and the test fixtures is in
[development.md](development.md#roaming-clients-and-fixtures).

QUIC connection migration: clients enable it (`multipathServiceType =
.handover`), but Network framework's QUIC listener on the OS 27 SDK keeps
replying to a client's old address, so a path change ends in reattachment to
the retained session instead ([specs/roaming.md §9](specs/roaming.md)
fallback). `MigrationTests` documents the listener behaviour and
`RoamingEndToEndTests` checks recovery to the same shell with each command
applied once.

## SSH keys and iCloud sync

[specs/ssh-identity.md](specs/ssh-identity.md) defines SSH keys as reusable
identities: Ed25519 or ECDSA (P-256, P-384, P-521) generation and import in
**Settings › SSH Keys**, device-bound P-256 keys in the Secure Enclave
(optionally requiring Face ID, Touch ID or the passcode), Keychain storage
policies, fail-closed sign-in, CloudKit metadata sync and account changes. Add
the shown public key to `~/.ssh/authorized_keys` on the Mac yourself. A
password can be saved in the device's Keychain from the sign-in prompt; it is
offered only to the same host, port and username, and removed if rejected. RSA
and keyboard-interactive authentication are unsupported because SwiftNIO SSH
lacks them ([specs/ssh-identity.md §13.4](specs/ssh-identity.md)).

**Settings › Connection** controls ordinary SSH recovery
([specs/roaming.md §9.1](specs/roaming.md)):
a dropped connection opens a new shell in the same screen, in bounded bursts
then once a minute, and says the previous shell was not resumed. Health checks,
TCP keepalive and an IPv4-only option apply to every SSH connection.

**Settings › iCloud Sync** appears only when the clients are
generated with `SWIFTTY_CLOUDKIT_CONTAINER` set to a provisioned container
(`Scripts/configure-links.sh`), or, on the Mac, when Swiftty.app is packaged
with it and a provisioning profile (see
[development.md](development.md#xcode-cloud-testflight-and-releases)).
Interrupted iCloud key operations are retried on returning to the foreground,
even when metadata sync is off. Only the current `hosts.json` snapshot version
is read; older files are rejected rather than migrated.
