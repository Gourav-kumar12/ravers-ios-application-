# Offline Groups: phone-to-phone protocol (iPhone and Android)

Both apps implement this byte for byte. iOS: `Ravers-ios/Features/Groups/SquadMesh.swift`,
`SquadBluetooth.swift`. Android: `features/groups/SquadMesh.kt`, `SquadBluetooth.kt`.

Online, everything goes through the server (`202612150002_offline_groups.sql`), so iPhone and Android
already share groups and messages there. This document is about chatting with no internet.

## Transports

| Between            | Transport                         | Notes                                   |
|--------------------|-----------------------------------|-----------------------------------------|
| iPhone and iPhone  | MultipeerConnectivity `ravers-grp` | fast Wi-Fi; also Bluetooth LE below     |
| any two phones     | Bluetooth LE (GATT)               | the only radio iPhone and Android share |

A phone may reach the same person over both; it then sends each message once, over the faster link.

## Bluetooth LE

- Service `F88B0001-3C25-415C-960B-FB446A4A4658`
  - RX `F88B0002-3C25-415C-960B-FB446A4A4658`: write without response (write also accepted), central -> peripheral
  - TX `F88B0003-3C25-415C-960B-FB446A4A4658`: notify, peripheral -> central
- Every phone advertises (peripheral) and scans (central) while the app is open and the user is in a group.
- Node id: 4 random bytes per start, written as 8 lowercase hex.
  - iPhone advertises the service UUID and local name `rg` + node (e.g. `rg1a2b3c4d`).
  - Android advertises the service UUID; the scan response carries service data for the service UUID = the 4 node bytes.
- A scanner connects when its own node id is smaller than the other's (string compare), so two phones open
  one link. If the advert shows no node id, it connects anyway and remembers the node from `hi`. If two links
  exist, both phones keep the one whose central has the smaller node and close the other.
- Central: (Android: request MTU 517) discover the service, enable TX notifications. The link is open once
  notifications are on. Peripheral: the link is open when that central subscribes to TX.
- Each direction is a byte stream, cut into chunks of at most (ATT MTU - 3) bytes, written / notified in order,
  one at a time (wait for the stack to be ready before the next chunk).

### Frames

`[type: 1 byte][length: 4 bytes, big endian][payload: length bytes]`, length <= 460000 (else close the link).

| type | payload |
|------|---------|
| 1 hi  | UTF-8 JSON `{"v":1,"n":"<node>","t":"<tags, comma separated>"}`, first frame each side sends |
| 2 data | one mesh message (below) |
| 3 bye | empty: "I'm closing this link" (a peripheral can't disconnect a central itself) |

On `hi`: if the tags share none of my groups (rule below), send `bye` and close. Otherwise the link is handed
to the mesh, which starts with `challenge`.

## Group tags (who may connect)

`tag(group, hour)` = first 5 bytes of SHA-256(UTF-8 `"ravers-grp|" + lowercase(group uuid) + "|" + hour`),
as 10 lowercase hex, where `hour = floor(unix seconds / 3600)`. A phone sends the tags of up to 30 of its
groups, sorted. Two phones share a group when one of the other's tags equals `tag(g, h-1|h|h+1)` for one of
my groups g. Only members know a group id, and tags change every hour.

## Mesh messages

One JSON object per data frame (Multipeer: per send). Absent fields are omitted. Unknown keys are ignored.

```
challenge {kind, nonce}                      nonce: base64 of 16 random bytes (16..64 chars accepted)
hello     {kind, uid, pk, sig}               sig over text(["squad-hello", uid, pk, nonce I was sent])
inv       {kind, group, ids}                 my recent signed message ids in a group we share
want      {kind, group, ids}                 ids I'm missing (max 100)
msg       {kind, group, id, uid, type, body, sticker?, lat?, lng?, at, name, pk, sig, photo?}
```

- `kind`: `challenge|hello|inv|want|msg`. `type`: `text|image|sticker|location`.
- `at`: seconds since 1970 as a JSON number. `photo`: standard base64 of the JPEG bytes.
- ids are lowercase UUIDs. Senders are only accepted after a valid `hello`, and only for groups both share.
- A phone that proves an account it isn't (bad signature, untrusted key) is disconnected.

### Signatures

- Keys: ECDSA P-256. `pk` = base64 of the 65-byte uncompressed point; `sig` = base64 of raw r||s (64 bytes).
- `text(fields)` = `"RVNEAR2"` + for each field `"|" + <UTF-8 byte count> + ":" + field`; sign its UTF-8 bytes with SHA-256.
- Message proof fields, in order:
  `"squad-msg", group, id, uid, type, body, sticker or "", coord(lat), coord(lng), floor(at), photoDigest`
  - `coord(v)`: `""` when absent, else C `printf("%.6f", v)` (round half even on the exact double; negative
    values keep their `-`, e.g. `-0.000000`). Senders round lat/lng to 6 decimals before signing.
  - `photoDigest`: `""` without a photo, else base64(SHA-256(JPEG bytes)).
- Trust: a key is accepted for an account when the server lists it (`nearby_keys`); if the server has never
  answered for that account, the first key seen is pinned.

### Accepting a message

Group known and both are members; id not seen; key trusted; signature valid; `at` within (now - 7 days,
now + 5 min); content as the server would store it (text = clean(body, 2000), caption clean(.., 500),
location label clean(.., 120), sticker `^[a-z0-9_]{1,32}$` with empty body, photo <= 300000 bytes and a
real image). Accepted messages are passed on once to the other connected members of that group.

`clean(text, max)`: drop U+0001..U+0009, U+000B..U+001F, U+007F; trim spaces (only U+0020) at both ends;
keep the first `max` code points; empty -> nothing.
