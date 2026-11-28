# SSH identity, Keychain storage and iCloud sync

An SSH identity is a reusable key: generated or imported, kept in the
Keychain, selected per host by UUID, and optionally shared across the user's
Apple devices by iCloud Keychain. Profiles and public identity metadata sync
separately through CloudKit. This covers the roaming clients only.

Status: implemented in `Sources/SSHIdentity` and `Apps/Store` (v0.3,
2026-11-20); device and CloudKit validation remains open
([todo.md](../../todo.md), §12).

## 1. Goal and interpretation

The design adapts the `chr33s/shell` app ("Shell") without reading its
storage, sharing its Keychain access group or CloudKit container, or depending
on it; cross-app migration needs a separate, explicit export/import design.
It supersedes the device-only credential-sync exclusion in
[roaming.md §2](roaming.md) for the §3.1 platforms and replaces label-driven
implicit key creation. Host trust, pairing codes, RST/1, SwiftMux ownership,
leases and ordinary-SSH fallback are unchanged. Numeric bounds are product
limits enforced in code.

## 2. Current implementation and required changes

Profiles hold UUID identity references, never secrets; a versioned snapshot
(§5) and identities replaced `hosts.json` and label-addressed Keychain items
(§9). Login and public-key display MUST be read-only: a missing key MUST NOT
create a replacement. Shell's log-only queue errors, retry-count pruning and
silent relaxation of authentication policy for synced keys are not copied.

## 3. Scope

### 3.1 Required first release

iPhone, iPad, the native Mac app and windowed visionOS, on the repository's
27.0 minimums and Swift 6.4. The Mac manages identities in **Window › Remote
Hosts** (⌘⇧R); its Keychain and sync depend on packaging (§10). Passwords keep
the existing prompt and session-memory behavior unless saved (§13.3). Import
passphrases are never saved.

### 3.2 Explicit exclusions

Deferred: user certificates, SSH agents, forwarding, ProxyJump, full
`~/.ssh/config` import, private-key export, automatic server authorization,
cross-app Shell vault sharing. Excluded: RSA and keyboard-interactive (§13.4).
tvOS keeps local key authentication, explicit generation and read-only login,
without import or cloud-sync UI. Watch has no credentials, identity store, SSH
connection or cloud entitlements.

## 4. User experience

### 4.1 Keys

**Settings → SSH Keys** (also from the host editor) lists name, algorithm,
SHA-256 fingerprint, storage policy and local availability, with Rename,
Copy/Export Public Key, Show Referencing Hosts and Delete.

- **Generate:** name, storage (default **This device only**), confirm. Save
  before publishing to the picker; show the public key and say the server must
  still authorize it.
- **Import:** a chosen file or explicit paste; never the clipboard unasked,
  never run as a command. Algorithm and fingerprint precede confirmation and
  any passphrase, which is requested only on save or repair; a wrong one saves
  nothing.
- **Detail view:** bound to the description and account generation it
  reviewed. An account change (even away and back), deletion or external
  metadata change voids its edits and confirmations until reopened; no
  callback resolves the old UUID against a replacement account's record.

### 4.2 Hosts and login

Authentication is **Password** or **SSH key**, picked by UUID: names need not
be unique and renames break nothing. An unavailable identity stays listed with
an explanation, never dropped or turned into Password. The selected identity
serves pairing, workspace discovery/bootstrap, ordinary SSH, attention
requests, reconnect and SFTP within existing attempt limits; no other key or
password is tried.

### 4.3 Sync controls and honest status

**Sync profiles and key metadata** and **Sync trusted hosts** are separate
toggles, off by default. Secret sync is per identity, chosen at creation or
import: metadata sync MUST NOT make device-only keys synchronizable.

Turning metadata sync off stops uploads at once even if the settings write
fails: Settings shows off, reports the failure and retries on refresh without
restarting uploads. Turning it on persists consent first. The trusted-host
toggle does the same for publishing and adopting trusted keys.

Metadata state (`off`, `pending`, `up to date`, `offline`, `account required`,
`error`) is separate from identity availability. A local Keychain write does
not show another device has the key; **Refresh** never claims to force iCloud
Keychain delivery.

## 5. Models and ownership

| Contract | Content |
| --- | --- |
| `AuthMethodReference` v2 | `password`, `key(identityID: UUID)`, preserved unsupported variants |
| `SSHIdentityMetadata` | UUID, name, algorithm, canonical public key, fingerprint, immutable storage policy, creation time, modification revision, optional tombstone; no private bytes or Keychain persistent references |
| `IdentityStoragePolicy` | `deviceOnly`, `iCloudKeychain`, `secureEnclave` (§13.2); immutable per UUID |
| `IdentityAvailability` | `available`, `unavailableOnThisDevice`, `awaitingKeyMaterial`, `protectedDataUnavailable`, `unsupported`, `deleted`, `integrityConflict`; local, never synced as authoritative |
| `SSHIdentityStore` | explicit generate/import/read/rename/delete; no load-or-create |
| `IdentityResolver` | exactly the selected UUID, public material checked against metadata, typed credential or failure |
| `ConnectionStore` | actor-owned, versioned, atomic non-secret snapshot: profiles, identities, trust metadata, pending mutations, server state, tombstones, operation journals |
| `ConnectionSyncCoordinator` | foreground CloudKit scheduling, account isolation, conflicts, durable acknowledgments; no access to secrets |

Private key material exists only in the Keychain adapter and short-lived
authentication/import operations; credential values MUST NOT conform to
persistence or diagnostic protocols that expose them. Related data, outbox and
checkpoint changes commit as one atomic snapshot before in-memory state
advances. Corruption is not an empty store: keep a recoverable previous
snapshot and never overwrite an unreadable store with defaults.

Bounds: 256 live hosts, 256 live identities, 1,024 live trust entries, 16 MiB
per snapshot, plus existing host-field validation. Tombstones count and are
never silently pruned; exhaustion is a visible, recoverable error.

### 5.1 Identity invariants

A UUID names one immutable key pair, never reused; rotation creates a new
identity and needs explicit host reassignment. Labels never resolve
credentials, and fingerprints never substitute one identity for another:
repairing a missing UUID by reimporting its public key requires confirming the
match. The same UUID with a different public key blocks authentication.

## 6. Authentication and key import

### 6.1 Connection sequence

1. Validate the profile and capture its identity reference.
2. Keep the unknown-host prompt and pairing-code checks; verify the host key
   on the authenticated transport, not only an earlier probe, before offering
   a credential.
3. Resolve the selected identity read-only, taking secret material only for
   the authentication and respecting protected-data availability.
4. Authenticate by SwiftNIO SSH public key (§13.1). A missing, rejected,
   deleted, unsupported or mismatched identity fails closed.
5. Release held material promptly; reconnects resolve again.

Cancellation prevents late authentication, generation, persistence and profile
changes. Background and noninteractive callers cannot open credential UI. Sync
changes and identity deletion affect only future attempts, never a captured
target, active session, live writer lease or remote process.

Lookups, SFTP and terminal screens capture a non-secret host/account/key
selection (public key, storage policy, record scope, account generation) when
opened and use only that. It is rechecked before each secret read, survives a
key rename, and never resolves a new account, replacement key, changed storage
policy or same-UUID replacement host. Authenticated connections continue.
Transfer checkpoints keep their owner and cannot be loaded by a replacement
target ([roaming.md §10](roaming.md)).

### 6.2 Import format and limits

Input is one `openssh-key-v1` Ed25519 identity, unencrypted or encrypted per
§6.4 (§13.1 adds ECDSA and PEM). Other ciphers, KDFs, algorithms, certificates
and public-only files get explicit unsupported-input errors.

Validate every length before allocation, key count, check integers,
deterministic padding, public/private consistency and complete consumption.
Limits, never weakened: 64 KiB input, one key, 1 KiB comment. Parsing runs off
the main actor with bounded concurrency; cancellation discards the result
before any persistence or profile change. Do not add Citadel, a second SSH
client, a general bcrypt package or private Swift Crypto symbols.

### 6.3 Passphrase-protected export

Deferred (§3.2). If added, export MUST write a standard encrypted
`openssh-key-v1` file: `bcrypt_pbkdf`, `aes256-ctr`, a fresh random 16-byte
salt, 100 to 1024 rounds, and a non-empty passphrase entered twice and never
written to a temporary file or CloudKit. No second KDF.

### 6.4 Passphrase-protected OpenSSH keys

Import reads encrypted `openssh-key-v1` files as `ssh-keygen` writes them. The
passphrase only decrypts; the key is then stored like any import (§7). No
passphrase, derived key or decrypted file is persisted, synced or logged.

- **KDF:** `bcrypt` only. `bcrypt_pbkdf` derives the cipher key then its IV,
  implemented locally (Blowfish expensive key schedule plus Swift Crypto
  SHA-512) with tables generated from the digits of pi by
  [gen-blowfish-tables.py](../../Scripts/gen-blowfish-tables.py). It is the
  only local cryptographic primitive and the only password KDF; tests keep
  reference Blowfish vectors and `ssh-keygen` fixtures.
- **Ciphers:** `aes128-ctr`, `aes192-ctr`, `aes256-ctr`, `aes128-cbc`,
  `aes192-cbc`, `aes256-cbc` via `_CryptoExtras`; `aes128-gcm@openssh.com`,
  `aes256-gcm@openssh.com` via Swift Crypto, tag after the encrypted section.
  `chacha20-poly1305@openssh.com`, 3DES and all others get a named
  unsupported-cipher error suggesting `ssh-keygen -p -Z aes256-ctr` on a copy.
- **Bounds, checked before work:** cipher and KDF both `none` or both set;
  salt 1–64 bytes; rounds 1–1024, more being an explicit work-factor error;
  encrypted section a whole number of AES blocks; GCM tag exactly 16 bytes;
  input consumed exactly.
- **Outcomes:** passphrase-required when none is given; wrong-passphrase on
  mismatched check integers or a failed GCM tag; both distinct from malformed
  input. Derivation runs off the main actor through the import gate and polls
  cancellation every round.
- **Hygiene:** passphrase bytes, digests, derived key and IV, Blowfish state
  and plaintext are cleared on every exit path, best effort (§7.2).

## 7. Keychain contract

### 7.1 Storage attributes

Secrets are `kSecClassGenericPassword` items: service
`dev.chr33s.swiftty.ssh-identity.v1`, account the lowercase identity UUID,
access group from build configuration, named on every scoped operation. §13.1
defines the payload.

| Policy | Synchronizable | Accessibility for new items |
| --- | --- | --- |
| This device only | `false` | `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` |
| iCloud Keychain | `true` | `kSecAttrAccessibleWhenUnlocked` |

macOS uses the data-protection Keychain, never the legacy file-based one,
except as §10 allows. Protection is unlocked-device, not per-use biometric:
never drop an authentication requirement to enable sync or describe app-level
biometric UI as hardware enforcement on a synced key.

### 7.2 Query, write, and error rules

- Every read and mutation names class, service, account, access group and
  exact synchronization policy; broad queries are diagnostic only.
- Create without overwriting; a duplicate holding a different key is an
  integrity failure.
- Only `errSecItemNotFound` means absence; locked data, cancelled
  authentication, missing entitlements and malformed material stay distinct.
- Durable non-secret intents order each change: record intent, write, read
  back and verify, publish metadata, mark completion. Failed steps retry after
  relaunch; the only verified copy is never deleted first.
- Orphan recovery stays in the app's exact namespace and never publishes an
  unapproved identity.
- Never log private bytes, passphrases, Keychain queries or imported file
  contents; redact sensitive screens when inactive.

### 7.3 Changing storage and deletion

Storage policy is immutable per identity in v1.

- **Create an iCloud copy:** a new UUID for the same key material after
  explicit consent; the original stays until deleted.
- **Delete this device-only identity:** local secret storage only.
- **Delete this iCloud identity:** deletes the synchronizable item and
  publishes a tombstone; warn that servers' `authorized_keys` are untouched.
- **Withdraw from iCloud and keep locally:** verify a new device-only identity
  and persist host reassignments before scheduling the old identity's
  tombstone and Keychain deletion; never presented as revocation.

Deleting a host never deletes an identity. A remote tombstone blocks new use
but deletes no unrelated or device-only item.

## 8. CloudKit synchronization

### 8.1 Container and records

Swiftty's own container (default `iCloud.dev.chr33s.swiftty`, set per build by
`SWIFTTY_CLOUDKIT_CONTAINER`), private database, zone `SwifttyConnectionsV1`.
Builds without it omit sync. Never reuse `iCloud.dev.chr33s.shell`.

| Record type | Payload |
| --- | --- |
| `SwifttyHostProfileV1` | stable host ID, nickname, host, port, username, explicit auth type and identity UUID, revision, tombstone |
| `SwifttySSHIdentityV1` | UUID, name, algorithm, public key, fingerprint, storage policy, creation/revision metadata, tombstone |
| `SwifttyKnownHostV1` | canonical host/port identity, algorithm and public key, fingerprint, trust provenance, revision, tombstone |

Record names derive from entity type and UUID, or for known hosts from a
versioned canonical endpoint encoding (DNS case, IPv6 and port as in
`SSHHostAddress`; no alias merging through resolution), never display text.

Cloud payloads, offline queues and local metadata MUST NOT contain private
keys, import passphrases, passwords, RST grants, attachment tokens, QUIC/TLS
private identities, live sessions, terminal contents, scrollback, command
history or device-local Keychain references. Keychain is the only secret-sync
channel. Do not claim every CloudKit field is end-to-end encrypted.

### 8.2 Durable foreground synchronization

Explicit CloudKit operations, queue and checkpoints behind an actor, run on
launch, foreground activation, Refresh and debounced local edits; no
CKSyncEngine, no background remote-notification execution.

- **Send:** commit a mutation with its outgoing operation before reporting
  Save complete; an acknowledgment removes only the revision it sent.
- **Fetch:** commit a page with its server checkpoint; keep a bounded opaque
  form of unsupported records and quarantine malformed ones; an expired change
  token forces a full refetch that keeps unsent changes and tombstones.
- **Failures:** conflict-aware saves with server change tags; bounded
  exponential backoff; quota, entitlement, schema and validation errors stay
  visible; nothing is dropped after a retry count.
- **Zone loss** never recreates or uploads an old account's cache.

### 8.3 Conflict and deletion rules

- Metadata conflicts resolve by a persisted logical revision
  `(counter, deviceID)`, not wall-clock time.
- Host/port/username/auth selection is one tuple whose concurrent conflicts
  need review. Same-UUID key-material changes are quarantined.
- Known-host conflicts are never last-write-wins: keep the local pin, block
  the connection and require explicit verification; a remote deletion leaves a
  review-required marker.
- Deletion wins per entity UUID; tombstones are not garbage-collected by time
  in v1.

### 8.4 Independent delivery and account changes

Profiles, identity records and Keychain items arrive in any order. Metadata
without a secret shows **Key not available on this device**; a secret without
approved metadata stays an orphan, never a login choice.

- Sync data is partitioned by CloudKit account, apart from local-only data; an
  account-generation token stops old-context results committing after a
  switch. The local snapshot is version 4 (§9); CloudKit schemas remain v1.
- iCloud identities and operation journals record the verified Keychain
  account, apart from the metadata-sync binding. Recovery must match it, and
  key visibility never grants upload consent.
- Identities, creations and deletions with no recorded account wait for
  explicit review in SSH Keys, which verifies fingerprint, key material and a
  stable current account. Nothing is replayed or deleted automatically, and
  any account, description or journal change voids the review.
- On sign-out or account switch: stop sync, invalidate in-flight work and
  quarantine the old account's state; never publish it to the new account or
  delete synchronizable Keychain items. Publishing to a new account needs
  explicit consent, and creating an iCloud identity a verified current
  account; local-only keys work without iCloud.

## 9. Existing data

Nothing is migrated: there is no installed base. `ConnectionStore` reads only
the current snapshot version; any other, including the version-1
`{"version":1,"hosts":[…]}` list, fails as unsupported and is left untouched.
Label-addressed Keychain items (service `dev.chr33s.swiftty.ssh-key`) are never
read. An unrecognized sign-in method is preserved as unsupported.

## 10. Implementation map and delivery sequence

Code: [Sources/SSHIdentity](../../Sources/SSHIdentity),
[Apps/Store](../../Apps/Store) and [Apps/Shared](../../Apps/Shared).

Access group: `$(AppIdentifierPrefix)dev.chr33s.swiftty`, expanded from one
build setting into entitlements and runtime configuration. CloudKit is enabled
only for participating direct clients, with the production schema deployed
before TestFlight verification. A missing capability never falls back to
plaintext files. SwifttyEngine, SwiftMux services, `swifttyd` and Watch get no
client credential access.

**Native Mac app (Developer ID, unsandboxed).** The macOS data-protection
Keychain needs a `keychain-access-groups` entitlement, which only a
provisioning profile grants; otherwise every call fails with
`errSecMissingEntitlement`.
[package-swiftmux.sh](../../Scripts/package-swiftmux.sh) has two modes:

- **With `SWIFTTY_PROVISIONING_PROFILE`** (Developer ID profile for
  `com.chr33s.swiftty` with Keychain Sharing): signed with
  `com.apple.application-identifier`, `com.apple.developer.team-identifier`
  and `keychain-access-groups` = `<TEAM>.dev.chr33s.swiftty`, the iOS group
  (`SWIFTTY_TEAM_ID`, default the profile's `TeamIdentifier`), plus Info.plist
  `SwifttyKeychainAccessGroup`. It uses `KeychainBackend.dataProtection` as iOS
  does, iCloud Keychain included. Adding `SWIFTTY_CLOUDKIT_CONTAINER`
  (provisioned in the profile) adds
  `com.apple.developer.icloud-container-identifiers`,
  `com.apple.developer.icloud-services` = `[CloudKit]`,
  `com.apple.developer.icloud-container-environment` = `Production` and
  Info.plist `SwifttyCloudKitContainer`, enabling sync (§8).
- **Without a profile** (a deliberate deviation from §7.1): device-only
  identities, Secure Enclave handles and saved passwords live in the
  file-based login Keychain (`KeychainBackend.file`), readable by the app's
  code signature. The iCloud Keychain policy reports a missing entitlement and
  `CloudKitConnectionDatabase.configured()` returns nil, so nothing syncs.

Client state lives in `~/Library/Application Support/Swiftty`; the removed
Catalyst client's data (`~/Library/Containers/dev.chr33s.swiftty`) is not
migrated.

Phases: P1 local identity, P2 key UI and import, P3 iCloud Keychain, P4
CloudKit, P5 release gates. A feature flag may hide unfinished UI but must not
erase credentials.

## 11. Acceptance criteria

Required evidence; signed-device and CloudKit gates stay open (§12).

| ID | Criterion |
| --- | --- |
| KEY-01 | Generated and imported keys authenticate after relaunch, same fingerprint |
| KEY-02 | Profiles share an identity; rename changes nothing else (§4.2) |
| KEY-03 | No key creation or password fallback on any path (§2) |
| KEY-04 | Host-key or pairing mismatch blocks credential offering (§6.1) |
| KEY-05 | Import failures, bounds, every cipher, cancellation (§6.2, §6.4); export per §6.3 |
| KEY-06 | Duplicate writes keep the identity; same-UUID mismatch fails closed (§7.2) |
| KEY-07 | Password, SSH, SFTP, roaming and attention paths keep existing behavior |
| MIG-01 | Non-current snapshot versions rejected unchanged (§9) |
| MIG-02 | Failure after any journal, Keychain or snapshot step recovers on relaunch (§7.2) |
| SEC-01 | No secrets in snapshots, queues, CloudKit, logs, crash or inactive-app snapshots |
| SEC-02 | Keychain attributes, scoping and missing-entitlement behavior on signed builds (§7.1) |
| SYN-01 | Signed devices A and B share an opted-in key; device-only secrets never reach B |
| SYN-02 | Any delivery order, offline, locked, no Keychain or account: no replacement or false claim (§8.4) |
| SYN-03 | Offline edit survives process death; ack of revision N keeps N+1 (§8.2) |
| SYN-04 | Failures never advance checkpoints or lose unsent changes (§8.2) |
| SYN-05 | Renames converge; tuple conflicts need review; key conflicts block (§8.3) |
| SYN-06 | No tombstone resurrection; disabling sync deletes no cloud secret (§8.3) |
| SYN-07 | Account switch mid-operation commits nothing from the old account (§8.4) |
| SYN-08 | Withdrawal keeps a verified local copy and claims no revocation (§7.3) |
| PLAT-01 | All targets build; physical iPhone/iPad, Mac (with and without profile), visionOS; versions recorded |
| PLAT-02 | tvOS local login only; Watch and host services gain nothing (§3.2) |
| REL-01 | Production schema and signed TestFlight cross-device runs; simulators do not count |

## 12. Decisions and remaining verification

Open release gates: the provisioned container and access groups; the
`_CryptoExtras` AES dependency staying the one swift-certificates links;
`bcrypt_pbkdf` timing on supported hardware (import's 1024-round bound); the
acceptance matrix (§11, §13.5).

## 13. Authentication methods beyond Ed25519 (v0.3)

All rules above apply: one selected credential, offered once, no fallback.

### 13.1 Key algorithms

| Algorithm | Wire name | Generate | Import |
| --- | --- | --- | --- |
| Ed25519 (default) | `ssh-ed25519` | Yes | `openssh-key-v1`, unencrypted or §6.4-encrypted |
| ECDSA P-256 / P-384 / P-521 | `ecdsa-sha2-nistp256` / `384` / `521` | Yes | The same, plus unencrypted SEC 1 `EC PRIVATE KEY` and PKCS #8 `PRIVATE KEY` on a named curve |

- `SSHIdentityMetadata.publicKey` is the canonical `"<type> <base64>"` line: a
  supported algorithm, re-serialized byte-for-byte by `NIOSSHPublicKey`, with
  matching algorithm field and `SHA256:` fingerprint.
- Keychain payload format byte: `1` Ed25519 seed, `2` curve tag plus raw ECDSA
  scalar, `3` Secure Enclave handle; anything else is `malformed`.
- ECDSA import checks curve against key type, strips the mpint sign byte,
  left-pads to the scalar size, and requires the derived public point to equal
  the private section's point and the public blob (`keyMismatch`). Encrypted
  PEM, explicit curve parameters, DSA and RSA get named errors.
- `SwifttySSHIdentityV1` stays schema v1; an unknown algorithm is kept opaque
  (`unsupported`), not malformed.

### 13.2 Secure Enclave keys

- **Policy:** `IdentityStoragePolicy.secureEnclave`: generation only, P-256
  only, only where `SecureEnclave.isAvailable`, never for imports
  (`unsupportedKeyType`).
- **Generation:** `SecureEnclave.P256.Signing.PrivateKey`, access control
  `privateKeyUsage` plus `userPresence` while **Require Face ID, Touch ID or
  Passcode** is on (the default).
- **Storage:** the sealed handle (`dataRepresentation`) is a generic-password
  item, service `dev.chr33s.swiftty.ssh-identity.v1.secure-enclave`, not
  synchronizable, `WhenUnlockedThisDeviceOnly`, hidden from software-key
  orphan recovery. A payload kind that does not match its namespace's policy
  is refused on write and read.
- **Other devices:** resolution reports **Not on this device**
  (`unavailableOnThisDevice`) with no copy, repair or iCloud-copy action.
- **Use:** signing may prompt for biometrics or passcode; automatic
  reconnection is foreground-only ([roaming.md §9.1](roaming.md)).

### 13.3 Saved passwords

- The password prompt offers **Save in Keychain**, off by default: a
  generic-password item, service `dev.chr33s.swiftty.ssh-password.v1`, account
  the lowercase host UUID, not synchronizable, `WhenUnlockedThisDeviceOnly`,
  never in snapshots, CloudKit, queues or logs.
- It records its host name, port and username and is offered only to that
  saved host at that exact endpoint (host name case-insensitive), never to a
  key host.
- It is deleted when rejected or when its host is deleted.

### 13.4 Excluded methods

- **RSA keys:** unsupported by SwiftNIO SSH; import reports
  `unsupportedAlgorithm("ssh-rsa")` and nothing falls back.
- **keyboard-interactive:** SwiftNIO SSH parses only `publickey`, `password`
  and `hostbased`; changing that package is not authorized here.
- **OpenSSH user certificates:** deferred (§3.2).

### 13.5 Acceptance

| ID | Criterion |
| --- | --- |
| ALG-01 | Each algorithm authenticates in-process; a wrong key is rejected (`SSHResilienceTests`) |
| ALG-02 | ECDSA and named-curve PEM fixtures import; other PEM is refused (`KeyAlgorithmTests`) |
| ALG-03 | Payloads round-trip; unknown formats and tampered metadata fail (§13.1) |
| SE-01 | Metadata without its item is `unavailableOnThisDevice`; software payloads refused (§13.2) |
| SE-02 | Signed-device run with and without user presence; item absent on a second device. **Pending.** |
| PW-01 | Saved passwords match only their endpoint; removed on rejection and host deletion (§13.3) |
