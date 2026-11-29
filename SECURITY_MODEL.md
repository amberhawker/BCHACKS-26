# Threat model: BCHACKS-26 (Mesh Sketch messenger)

Status: built from the code plus Amber's answers (2026-11-29). Facts from Amber are marked **[user]**; everything else is inferred from the code.

## System overview and trust boundaries
Flutter app (`flutter_app/`) forked from the Ditto Flutter quickstart. Users draw 8x8-pixel-style sketches and send them over a Ditto mesh (Bluetooth LE, P2P Wi-Fi, LAN multicast) and, optionally, Ditto cloud (`DITTO_SERVER_URL`, WebSocket). There is no backend or infrastructure code of its own; Ditto Portal is the only server-side component.

Trust boundaries:
1. Device <-> other mesh peers (any device running the app with the same Ditto database ID).
2. Device <-> Ditto cloud (Big Peer) over WebSocket.
3. App process <-> local device storage (`SharedPreferences`).
4. Build artifacts (APK/IPA/web bundle) <-> whoever obtains them: the bundled `.env` asset ships inside the build.

## Components
| Name | Code |
|---|---|
| **Sync & Auth** | `lib/ditto_manager.dart`, `lib/mesh_config.dart`, `.env.sample`, `lib/main.dart` |
| **Messaging Data** | `lib/messages_repository.dart`, `lib/message.dart`, `lib/messenger_session.dart`, `lib/active_unicast_store.dart` |
| **Crypto & Identity** | `lib/message_crypto.dart`, `lib/user.dart`, `lib/local_user_store.dart`, `lib/address_book_store.dart`, `lib/mesh_peer_resolver.dart` |
| **UI** | `lib/widgets/`, `lib/ui/`, `lib/drawing_model.dart`, `lib/pixel_font.dart` |
| **Platform Config** | `android/`, `ios/`, `macos/`, `windows/`, `web/`, `.github/workflows/ci.yml` |

## Entry points and who can reach them
- Ditto sync of `users` and `messages` collections: `MessagesRepository.start` subscribes to `SELECT * FROM users` and `SELECT * FROM messages`, so every peer receives and relays every document, including documents not addressed to it. Any peer can insert or update any document.
- Ditto presence metadata (`ditto.presence.peerMetadata`): `userId`, `name`, `publicKey`, read by `MeshPeerResolver._peerToDiscovered`.
- Ditto cloud WebSocket using the development token.
- Local UI input (drawings, display name, nicknames).
- Build-time `.env` asset (`DITTO_DATABASE_ID`, `DITTO_DEVELOPMENT_TOKEN`, `DITTO_SERVER_URL`, `MESH_UNICAST_MAX_HOPS`, `DEV_ALLOW_CLOUD_PEERS`).

## Assets
**[user]** Critical: privacy of direct (encrypted) sketches; sender authenticity (no impersonating another user); availability and integrity of a user's messages (others cannot delete or tamper with them).
- Content of direct (encrypted) sketches.
- Device X25519 private key (`local_user_private_key` in `SharedPreferences`, plaintext).
- Integrity of sender identity (who a message is from) and of a user's own messages (seen/deleted flags).
- Ditto database credentials (database ID + development token).
- Nearby "main unicast" sketches: plaintext by design, sent to every peer within `maxHops`.

## Attacker profiles
- **[user]** Who can get the app: hackathon demo only, used by Amber's team and the judges. There is no public sign-up or distribution, so attackers who need a build of the app are limited to that group or someone they hand a build to.
- **[user]** The bundled Ditto development token is a real issue; Amber plans to move to proper Ditto auth. Findings about it keep full weight.
- A1 Malicious mesh peer: runs the app (or a modified build) near the victim, or anywhere via Ditto cloud with the extracted token.
- A2 Passive relay peer: honest app that stores and forwards all documents.
- A3 Anyone holding a build: can extract the bundled `.env` and the development token.
- A4 Local attacker with access to an unlocked/rooted device or its backups.

## Existing controls
- E2E encryption for direct messages: X25519 ECDH + HKDF-SHA256 + ChaCha20-Poly1305 with AAD `senderId:recipientId` (`MessageCrypto`).
- Local observer only surfaces messages where `recipientId` or `senderId` equals the local user (`_registerMessagesObserver`).
- Parameterized DQL everywhere in `messages_repository.dart`, enforced by `test/dql_safety_test.dart`.
- Presence metadata size-bounded and never includes private keys (`buildLocalPeerMetadata`).
- Cloud peers excluded from nearby targets unless `DEV_ALLOW_CLOUD_PEERS` and the UI toggle are both on (`isAllowedTransport`).
- Android release CI builds a debug APK only; workflow permissions `contents: read`.

## Security invariants
- **Authentication / identity (CWE-287, CWE-290)**: Ditto runs with `Authenticator.developmentProvider`, so every peer has full read/write on every collection. Identity is a self-asserted UUID plus public key learned trust-on-first-use from presence metadata, the `users` collection, message `senderPublicKey` or the envelope's `senderPublicKey`. Invariant that should hold: a message's `senderId` must be bound to a key the reader already trusts for that user. Gap: `MessageCrypto.decryptDrawing` falls back to the envelope's `senderPublicKey` when no peer key is known, and unencrypted messages carry no authentication at all, so any peer can claim any `senderId`.
- **Authorization / data integrity (CWE-639, CWE-284)**: `markSeen` and `deleteMessage` update by `_id` only; `upsertUser` uses `ON ID CONFLICT DO UPDATE`. Nothing in Ditto's dev auth stops a peer from overwriting another user's `users` document (public key substitution) or flagging other users' messages `deleted`. Invariant: a device only mutates documents it owns (`senderId` / `_id` equals local user); readers must not trust remote mutations of another user's records. Gap: enforced only by honest clients.
- **Confidentiality of synced data (CWE-200)**: all `messages` sync to every peer. Direct sketches must always go through `sendEncryptedMessage`; `sendUnencryptedMessage` is only for the intentional nearby broadcast. Plaintext metadata (senderId, recipientId, senderName, timestamps, batchId) is visible to all peers.
- **Cryptography (CWE-327, CWE-323)**: use `cryptography` package primitives via `MessageCrypto` only; nonces come from `Chacha20.poly1305Aead().encrypt` (random 96-bit) and must never be supplied by callers. Static-static ECDH gives no forward secrecy; HKDF has no salt. Private keys must never be written to Ditto, presence metadata or logs.
- **Secrets (CWE-798, CWE-312)**: `.env` is a Flutter asset, so `DITTO_DEVELOPMENT_TOKEN` is extractable from every build (APK, IPA, web bundle). The private key is stored unencrypted in `SharedPreferences` rather than Keychain/Keystore.
- **Injection (CWE-943)**: every DQL value bound through `arguments:`; no string interpolation into `execute`, `registerObserver` or `registerSubscription`.
- **Untrusted input parsing / DoS (CWE-20, CWE-400)**: `Message.fromJson`, `User.fromJson`, `DrawingPayload` parsing and envelope decoding consume peer-controlled data; malformed documents must be skipped (try/catch already wraps the observers) and drawing sizes bounded so a hostile document cannot crash or freeze the UI or exhaust storage.
- **Transport / platform (CWE-319, CWE-295)**: Android `network_security_config.xml` permits cleartext globally and trusts user-installed CAs; `usesCleartextTraffic="true"`. Ditto debug logging (`LogLevel.debug`) is on in all builds.
- Not applicable: SSRF, XSS/CSRF, path traversal, server-side deserialization (no server, no WebView, no file paths from peers).

## Out of scope / accepted risk
- **[user]** Nearby plaintext unicasts (`sendUnencryptedMessage`, `encrypted: false`) being readable by every mesh peer is intended, not a bug. Their plaintext content being visible is not a finding; spoofing or tampering with them still counts under sender authenticity and integrity.
- **[user]** No infrastructure repository: the only server side is Ditto cloud configured through the Ditto Portal (not in the code).

## Open questions
- Ditto Portal permissions and the planned production auth provider are not visible in code.
