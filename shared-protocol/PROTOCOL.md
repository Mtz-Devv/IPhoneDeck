# iPhoneDeck WebSocket Protocol Specification (v1.0)

iPhoneDeck uses a bidirectional JSON-over-WebSocket protocol over local Wi-Fi (optimized for Wi-Fi 6 / 5 GHz LANs) protected by **ephemeral ECDH P-256 key agreement, TOFU ECDSA server identity pinning, and AES-256-GCM envelope encryption** (powered natively by Apple `CryptoKit` on both macOS and iOS).

---

## 1. Service Discovery (Bonjour / mDNS)

- **Service Type:** `_iphonedeck._tcp.`
- **Transport:** RFC 6455 WebSocket over TCP (`ws://<host>:<port>`) with mandatory application-layer **ECDH P-256 + AES-256-GCM** encryption
- **Default Port:** `8766` (falls back to an ephemeral port if occupied; clients MUST always use the port resolved via `NWBrowser` / Bonjour)
- **Peer-to-Peer (AWDL):** Disabled (`includePeerToPeer = false`) so the service is only reachable on the trusted local LAN
- **Max Inbound Frame Size:** `64 KB` (`65536` bytes)
- **Max Concurrent Connections:** `8`
- **TXT Record Keys:**
  - `version`: `"1.0"`
  - `host`: macOS localized computer name (e.g. `"MacBook Pro"`)

---

## 2. Message Envelope

Every WebSocket **text** frame MUST be a UTF-8 encoded JSON object with the following envelope:

```json
{
  "type": "MESSAGE_TYPE",
  "timestamp": 1733640000000,
  "payload": {}
}
```

| Field | Type | Description |
| :--- | :--- | :--- |
| `type` | `string` | Message discriminator (`UPPER_SNAKE_CASE`). |
| `timestamp` | `int64` | Unix epoch timestamp in **milliseconds**. |
| `payload` | `object` | Message-specific JSON object (`{}` when empty). |

---

## 3. Cryptographic Handshake, Pairing & Heartbeat

### 3.1 Ephemeral ECDH P-256 + TOFU ECDSA Identity Handshake
1. **Server Hello (`Mac -> iPhone`):** Immediately upon WebSocket open, macOS generates a fresh ephemeral `P-256` keypair and a 16-byte `serverNonce`, signs `ephemeralPublicKeyDER || serverNonce` with its persistent Keychain `P-256` identity key (`ECDSA-SHA256`), and sends `SERVER_HELLO`.
2. **Client Verification & Hello (`iPhone -> Mac`):**
   - iOS verifies the `P-256` ECDSA signature against `identityPublicKey`.
   - If iOS already holds a pinned `serverFingerprint` (`SHA-256(identityPublicKeyDER)` first 8 bytes hex) in iOS Keychain, it verifies the fingerprint matches in constant time (blocking active MITM attacks).
   - iOS generates its own ephemeral `P-256` keypair and 16-byte `clientNonce`, sends `CLIENT_HELLO`, and both peers derive a 256-bit session key via:
     `HKDF-SHA256(ikm = ECDH(P-256), salt = serverNonce || clientNonce, info = "iPhoneDeck-v1-AES256GCM", L = 32)`
3. **Encrypted Transport (`ENCRYPTED`):**
   - After `CLIENT_HELLO`, all frames in both directions MUST be wrapped inside `type: "ENCRYPTED"` using **AES-256-GCM** (random 96-bit `iv`, `ct = ciphertext || 128-bit GCM tag`). Any unencrypted application frame is immediately dropped and disconnected.

### 3.2 Authentication & Brute-Force Protection
- **Silent Reconnect:** If iOS holds a persistent `token` (stored in iOS Keychain with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), it immediately sends `AUTH_REQUEST` with `token`.
- **Initial Pairing:** Otherwise, iOS prompts for the **6-digit PIN** displayed in the macOS menu bar popover and sends `AUTH_REQUEST` with `pin`.
  - PINs expire after **5 minutes** (auto-refreshed when opening the macOS popover if expired, or manually on demand).
  - PINs and tokens are verified in **constant time**.
  - After **5 failed PIN attempts**, pairing locks out for **60 seconds**, the current PIN is immediately rotated, and the offending connection is disconnected.
- On `AUTH_RESULT(success: true)`:
  - iOS pins the server's `identityPublicKey` SHA-256 fingerprint (TOFU) and stores the persistent token in **iOS Keychain**.
  - macOS persists paired devices in **macOS Keychain** and immediately pushes initial snapshots: `DECK_CONFIG`, `SYSTEM_METRICS`, `MEDIA_STATE`, and active `MAC_NOTIFICATION` items.
- Unauthenticated sessions are automatically pruned after **90 seconds** regardless of `PING` traffic.

### 3.3 Heartbeat (`PING` / `PONG`)
- iOS sends `PING` every **5 seconds** over the encrypted channel.
- macOS immediately responds with `PONG`.
- If iOS receives no inbound traffic for **15 seconds**, it closes the socket and reconnects with exponential backoff (`1s -> 2s -> 4s -> 8s -> 10s max`).
- macOS closes idle authenticated connections after **20 seconds** without inbound traffic.

---

## 4. Handshake & Wrapper Payloads

### 4.1 `SERVER_HELLO` (`Mac -> iPhone`, cleartext handshake)
```json
{
  "type": "SERVER_HELLO",
  "timestamp": 1733640000000,
  "payload": {
    "ephemeralPublicKey": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE...",
    "identityPublicKey": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE...",
    "serverNonce": "base64-16-bytes",
    "signature": "base64-der-ecdsa-signature"
  }
}
```

### 4.2 `CLIENT_HELLO` (`iPhone -> Mac`, cleartext handshake)
```json
{
  "type": "CLIENT_HELLO",
  "timestamp": 1733640000020,
  "payload": {
    "ephemeralPublicKey": "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE...",
    "clientNonce": "base64-16-bytes"
  }
}
```

### 4.3 `ENCRYPTED` (Bidirectional AES-256-GCM envelope)
```json
{
  "type": "ENCRYPTED",
  "timestamp": 1733640000050,
  "payload": {
    "iv": "base64-12-bytes",
    "ct": "base64-ciphertext-plus-16-byte-gcm-tag"
  }
}
```

---

## 5. iPhone -> Mac Inner Messages

- `AUTH_REQUEST`: `{ "pin": "482915", "token": null, "deviceName": "iPhone 15 Pro" }`
- `EXECUTE_ACTION`: `{ "buttonId": "550e8400-e29b-41d4-a716-446655440000" }`
- `MEDIA_COMMAND`: `{ "command": "PLAY_PAUSE" | "NEXT" | "PREVIOUS" | "VOL_UP" | "VOL_DOWN" | "MUTE_MIC" }`
- `DISMISS_NOTIFICATION`: `{ "notificationId": "notif-8f3c2a1b" }`
- `PING`: `{}`

---

## 6. Mac -> iPhone Inner Messages

- `AUTH_RESULT`: `{ "success": true, "token": "id_...", "serverName": "MacBook Pro", "reason": null }`
- `PONG`: `{}`
- `DECK_CONFIG`: Full list of `5x3` pages and buttons (`slotIndex` `0..14`). On iPhone, `SF_SYMBOL` buttons render natively with Apple's built-in `Image(systemName:)` (no PNG round-trip needed unless `APP_ICON` is selected, which uses `iconBase64`).
- `SYSTEM_METRICS`:
  ```json
  {
    "cpuPercent": 19.4,
    "ramUsedGb": 11.42,
    "ramTotalGb": 32.0,
    "tempCelsius": 46.5,
    "outputVolume": 54,
    "isMicMuted": false,
    "batteryPercent": 86,
    "isCharging": true,
    "netRxKBps": 272.0,
    "netTxKBps": 44.5
  }
  ```
- `MEDIA_STATE`: Spotify / Apple Music state with `artworkId` deduplication (`artworkBase64` only sent on track artwork change or initial snapshot).
- `MAC_NOTIFICATION` & `NOTIFICATION_DISMISSED`: Mirrored macOS NotificationCenter banners and cross-device dismiss sync.
- `ACTION_ACK`: `{ "buttonId": "...", "success": true, "message": "Abierto Safari" }`
