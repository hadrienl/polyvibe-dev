# 0040 — Mobile companion: a direct channel in the foreground, CloudKit for the rest

- Status: accepted
- Date: 2026-10-16
- Issues: [#347](https://github.com/hadrienl/vibe-manager/issues/347) (proof),
  [#368](https://github.com/hadrienl/vibe-manager/issues/368) (trials and this record)

## Context

An iPhone application should let the user drive Vibe Manager from away from the Mac: see the
sessions, answer an agent, follow a conversation. Two needs, of different shapes:

- **The application open**: an active, reactive channel to the Mac, both ways, for as long as the
  user looks at it.
- **The application in the background or the phone locked**: nothing but a visible notification
  when an agent waits for the user (a permission, a question). iOS suspends a background
  application's connections anyway.

One constraint rules out most of the field: **the project pays for nothing** — no relay, server,
VPS or SaaS of its own. A provider's free tier is acceptable only as an exceptional fallback, never
as the normal path. The products that do this today (Anthropic's Remote Control, OpenAI's Codex
mobile, Happy) all go through a relay their maker runs; that is the one thing this project cannot
have.

Two more constraints come from earlier records. The application holds no iCloud entitlement
(ADR 0021: no provisioning profile, a designated requirement that survives updates), so whatever
talks to iCloud on the Mac lives in a process of its own. And a Mac asleep cannot be woken by a
push: the companion says « Mac en veille », it does not try.

The POC branch `poc/347-mobile-companion` built and tried every piece below on a device (iPhone 15,
Wi-Fi and 4G, Mac on a home connection with IPv4 and IPv6). It is not merged; this record is what
#347 and #368 leave on `main`.

## Decisions

### A helper owns iCloud on the Mac

`Vibe Manager Companion.app`, in `Contents/Helpers`, with its own App ID
(`eu.hadrien.VibeManager.CompanionAgent`) and its own provisioning profile, holds iCloud and the
pushes. The application starts it, talks to it over a Unix socket whose peer each side checks
against its designated requirement (as ADR 0017 does for the terminal host), and hands it what it
publishes: presence, the sessions' summaries, the requests. The application keeps no profile and
its entitlements stay the microphone's alone. When the link closes, the helper writes the Mac
offline and quits.

A helper app with its own Developer ID profile inside another app's bundle is a supported layout
(Apple DTS). Xcode's automatic signing made the profile itself, valid for 18 years; if it ever
expired or were revoked, the helper would no longer launch, the application would.

### CloudKit: presence, discovery and requests

The private database of the user's iCloud account, in a custom zone, carries what must survive the
application being closed: whether the Mac is online, its sessions, its iroh address (below), and
the agents' requests. It costs the project nothing — each user's private database counts against
their own iCloud storage — and needs no account of ours.

- **Polling, not silent pushes.** CloudKit's silent pushes are rationed (one or two an hour at
  best, dropped past that) and unreliable on macOS since Sonoma; `CKSyncEngine` alone fetched late
  on the Mac. Each side asks the zone directly — the Mac every 5 s, the phone every 10 s while
  open; a fetch with nothing new is one request and pushes nothing to anyone. Two hours of it
  (≈ 1,500 fetches) met no rate limit.
- **Visible notifications by subscription.** The phone saves a `CKQuerySubscription` on the
  request record type with a generic alert (« Un agent attend votre réponse ») and
  `shouldSendMutableContent`. CloudKit itself sends the push; no server of ours is involved.
- **Nothing readable at Apple's push service.** A request's words — session, agent, question — are
  in `encryptedValues`. A Notification Service Extension on the phone fetches the record, decrypts
  it and writes the real title and body before iOS shows the alert; on any failure or timeout the
  generic alert goes out as it came. Without Advanced Data Protection Apple holds the keys of
  `encryptedValues`, so this is encryption at rest and in the push, end to end only with ADP.

Tried on the device: alerts on a locked phone, on Wi-Fi and 4G, with the application killed, the
text decrypted by the extension.

- **Answering from the alert (#401).** A permission's alert offers Allow — after Face ID or the
  code — and Deny. iOS wakes the application in the background for a few seconds: the answer goes
  as an `answer` record of the private database, one CloudKit write, rather than over iroh, whose
  connection may not be made in that time. The Mac's helper hands it to the application, which
  gives it only if that very request still waits, then deletes it; an answer more than 10 minutes
  old is deleted unread. A question's alert opens the session.

### The live channel: iroh, direct first

While the application is open, the phone and the Mac talk over [iroh](https://www.iroh.computer)
(QUIC, the peers named by their public keys). The helper binds an endpoint at launch and publishes
its endpoint ID and home relay in the Mac's record; the phone dials what it reads there. iroh
coordinates through a relay for the first round trip, then punches a direct path and moves to it.
The channel closes when the application goes to the background and is made anew when it returns.

Measured on the device (echo every second, 134 round trips):

| Situation | Path | Round trip (p50 / p95) |
|---|---|---|
| Setup | relay ~1 s, then direct | first echo in 0.2 s |
| Shared Wi-Fi | direct | 12 / 91 ms |
| 4G | direct (IPv6 on both ends) | 57 / 280 ms |
| Wi-Fi → 4G, application open | direct, path migrated without reconnecting | one echo at 1.5 s |
| Back from the background | new connection, direct in ~1 s | 9 / 13 ms |

Two round trips in 134 went through the relay. The macOS application firewall, enabled, did not
stop the direct path.

Layers, in order:

1. **Direct** — same network, or a hole punched through the NATs (published figures: about 70 % of
   pairs over IPv4; IPv6 on both ends, as in the trial, usually connects directly).
2. **n0's public relays** — free, without an account, rate-limited and offered for development and
   hobby use. They carry the first round trip and the pairs no hole can be punched for (carrier
   CGNAT on IPv4 alone). Acceptable as a fallback under the cost rule, not as the normal path.
3. **CloudKit** — the last resort: when neither of the above connects, the application falls back
   to the records and their polling, slower but always there.

Once the Mac's address is known, the channel no longer depends on iCloud: during the trials
`cloudd`, the macOS iCloud daemon, hung for three days (« C2 callback hung » every minute) and the
Mac looked offline to the phone while nothing else was wrong. A relaunch of `cloudd` cured it.

### The schema: a container to try in, the real one deployed once

CloudKit's Production schema only grows: types, fields and indexes can be added, never removed,
renamed or changed (a field created in clear can never become encrypted). Any build signed with
Developer ID, which is how releases ship (ADR 0021), is allowed CloudKit's **Production**
environment alone, and the pushes' production; the Development environment is out of its reach.

So the trials ran in a container of their own, `iCloud.eu.hadrien.VibeManager.Debug`, whose schema
was deployed to Production; the real container, `iCloud.eu.hadrien.VibeManager`, has nothing in
Production. Its schema is deployed once, when the implementation has settled it. A container can be
neither deleted nor renamed; the trial one stays, unused, at no cost.

## Consequences

- iroh adds about 11.5 MB stripped to each binary that links it (the iOS application, the helper),
  and the helper is arm64 only, macOS 14.5 or later. The application itself does not link it.
- IrohLib 1.1's Swift bindings panic on every `watch*` call ("there is no reactor running"); the
  POC polls `paths()` every second and `addr()` every 30 s instead. To report upstream.
- The direct channel authenticates the phone (#398): each iPhone writes its endpoint ID in a
  `device` record of the user's private database, the helper admits those alone and logs the others,
  and Settings › iPhone Companion removes a phone's record. The helper keeps its secret key in the
  Keychain, one per installation (#397).
- Releases carry the helper (#397): `release.sh` signs it with its Developer ID profile — a secret
  of the release job — in CloudKit's Production, notarizes it with the application, and checks the
  application keeps its designated requirement and the microphone's entitlement alone. Every build
  of the maintainer's team uses Production, so the phone sees a release and a local build alike.
  The companion is off until the user turns it on in the settings.
- The phone sees the Mac only while it is awake and its helper running; a Mac asleep is said so.
- n0 may change the terms of its public relays. If they went, the direct path and CloudKit would
  remain; a relay of our own would cost money and is not an option under the cost rule.

## Alternatives set aside

- **A relay of our own, or a paid tier** (n0 Pro, a VPS, a SaaS): the way the other products work,
  ruled out by the cost rule.
- **CloudKit alone, live channel included**: no push fast enough to carry a conversation, and
  polling every second would be a request a second per user, for nothing most of the time.
- **Silent pushes for the requests**: rationed by the system, dropped when it decides, not visible.
- **The local network only** (Bonjour, `Network.framework`): free and fast, but useless away from
  home, which is the point of a companion.
- **A neutral `Envelope` record type** with one encrypted payload, so that the schema never has to
  change again: kept as an option for the implementation, which will settle the record types before
  the real container is deployed.

## Amendment — the shown session’s usage (#631)

Protocol 5 adds `sessionUsage(RemoteSessionUsage)` on the direct channel only. A phone’s existing
`show(sessionID:)` starts a counted watch of that session in `UsageModel`, including its descendants
when it is a coordinator. Changing the shown session, saying hello again or disconnecting releases
the watch without releasing another phone’s or the Mac’s. Phones older than protocol 5 do not
start a usage watch.

The Mac sends the context share it computes against the CLI’s compaction threshold, running time,
reported tokens, costs by model and the coordinator’s total and children. Amounts are converted
into the Mac’s selected currency before transmission; the phone formats numbers in its own locale.
Unknown prices remain unknown and are excluded from totals. An unchanged snapshot is not sent
again. Disabling tracking sends a clearing snapshot; the phone also clears usage when changing
session or losing the channel. None of these figures are written to CloudKit.

On the phone the context ring, share and costs follow the agent’s state under the conversation’s
title. Narrow headers drop the family total, then the cost, keeping the ring and share (running
time when the context window is unknown). The title stays a label. “Usage” in the “More” menu
opens the detail sheet, with a row per child and no navigation into the children. Runs, responses
and price-source details remain on the Mac, as agreed in the validated design of #631.

## Amendment — a message's files sent ahead of it (#698)

A message carried its files inline, in base64 in its JSON: one frame, so 12 MB at most
(`RemoteFrame.maximumBinaryLength`), and a few seconds of 1080p video already weigh more. Protocol 7
sends them ahead of the message instead, and the message names them.

- **Chunks, acknowledged.** The phone cuts each file into chunks of 1 MB (`RemoteTransfer`), each
  carrying a transfer identifier of the phone's, its index, the count and the file's name and
  length, and sends them as `fileChunk`, four at most on their way. The Mac writes each chunk to
  disk as it comes and answers `transferReceived` with the chunks it holds; neither end holds more
  than a few chunks in memory, and the phone's composer shows the share acknowledged. A video is
  read from a copy on the phone's disk a chunk at a time, never whole. Small chunks keep a slow
  link — a relay, a weak 4G — acknowledging often: the phone gives up only after 60 s without any
  acknowledgement progress. The Mac refuses the chunks of a phone that sends more than twice the
  window ahead of its acknowledgements.
- **The message names the transfers, and is answered.** Once every file is whole on the Mac, the
  phone sends `sendTransferred` (or `sendReplyTransferred`) with a request identifier and the
  transfer identifiers. The Mac moves the files into the message's own attachments folder, hands
  them to the conversation's composer as before, and answers `transferredSent`: whether the message
  went, and why not. A message naming a transfer it does not hold whole — unknown, incomplete,
  another connection's — is refused with `filesMissing`; nothing is sent, and the files it named
  are deleted. The phone clears its composer and deletes its copies of the files only once the Mac
  said the message went; otherwise everything stays for another try.
- **Bounded.** Files on their way live under `Companion/Incoming`, apart from the attachments, in a
  folder per transfer whose name the Mac chooses; the phone's name is reduced to one name of that
  folder (`RemoteTransfer.safeName`). The Mac takes, whole and partial files counted together and
  each transfer as at least a 4 KB block: 500 MB and 32 transfers per phone — per iroh endpoint,
  across its connections and conversations (`fileTooLarge`, `tooManyFiles`) —, 1 GB for every phone
  together, and nothing that would leave less than 2 GB free on its disk (`macCannotStore`).
- **Nothing left behind.** A transfer is deleted when the phone cancels it (`cancelTransfer`), when
  its connection closes or says hello again, when the link to the companion's agent is lost or the
  companion turned off, when its connection says nothing of its transfers for 10 minutes — any
  chunk keeps all of them, so a file finished early waits for the next ones; swept every minute —,
  when the message that names it is not sent, and at launch.
- **No resume.** A lost connection ends the sending; the files are sent again from the start. The
  phone keeps the screen awake while it sends, and asks iOS for background time so that a short
  switch to another application does not cut it.
- **An older Mac.** A Mac before protocol 7 would skip `fileChunk` without a word. The phone checks
  `CompanionRemote.takesFileTransfers` on the Mac's welcome and sends such a Mac its files inline,
  as before, 12 MB at most; its composer says so when a file would take a message past it.

On the phone, Photos offers videos beside the photos — a video is handed over as a file by
`Transferable`, under its own extension, never decoded — and the camera films as well as it
photographs. Files keep their size: no re-encoding, the limit being 500 MB.

## Amendment — what the phone reads, away from the main actor (#919)

On a Mac under heavy load, the main thread spends most of its time laying out the window. Every
word of the phone used to wait behind it, one after the other, and the helper's `hello` reached the
application 30 s to 2.5 min after the phone connected: the phone showed nothing meanwhile. The
mirror of an Android device, served by the helper alone, stayed smooth.

- **The feed.** `CompanionRemoteFeed`, an actor of its own, takes each word of the phone before the
  main actor does. It answers `hello` at once — the welcome and the last list of sessions known,
  read once at launch so that the first phone has it — and serves the conversation the phone
  shows: what the follow of its transcripts publishes (`FollowConversation.watch`), made into a
  `RemoteConversation` there, at most every 250 ms. The passage a reply quotes is prepared from
  it, and a pictured attachment served, there too.
- **One reading of a transcript.** The watch shares the follow the session's model reads. A session
  the Mac does not show has none: the watch starts one, resuming what an earlier follow put aside,
  and hands it to the model that asks for one later; it stops with its last watcher, unless a model
  reads it. The window lays out nothing for a phone: the conversation is no longer counted as shown
  for it, and a watched one is published at the pace of one on screen.
- **The main actor hands over what it alone knows.** The sessions are read under observation, at
  most every 400 ms, with the sessions as it holds them — what a follow is started from —, the
  request each waits on and its theme; the reading goes to the feed, which sends the list when it
  changed and the shown conversation again when its request or theme did. Nothing is read once the
  last phone left, until the next one says hello. Everything else — a message, an answer, a status,
  a creation — is the main actor's, in the order the phone sent it, without the link waiting for it.
  A reply sent is checked against what the phone was shown.
- **The agent gone, its phones gone.** When the companion's agent disconnects or is replaced, the
  link says each of its phones left; when it is given up for good, or turned off, the feed lets go
  of every phone before the main actor's turn comes, so that a phone saying hello next is kept.
- **In order, the stale replaced.** What goes to the phones, from the feed and from the main actor,
  leaves through one queue, in the order it was sent. In the helper, a phone's messages are written
  one after the other, never by a task each; there as in the application, a conversation still
  waiting is replaced, in its place, by a newer one of the same session, and a list of sessions by a
  newer list (`RemoteOutbox`): what was sent after it still comes after, the list holding a session
  created before the answer that names it (#697). Over a relay, a write takes a round trip:
  superseded conversations no longer pile up in front of the latest. The protocol does not change.

## Amendment — a conversation from its end, by pages (#936)

A long conversation opened on the phone used to fill up from its first message. The follow reads a
transcript from its start and, while it catches up, publishes what it read so far every 250 ms: the
start of the history, which the feed sent the phone each time. And the phone was always sent the
last 300 entries, whole, at each change, with no way to ask for anything else.

- **Nothing before the end is read.** A `ConversationSnapshot` says whether every transcript was
  read to its end since it was last started (`isCaughtUp`), a reading resumed where it was put
  aside included, outside its comparison: the Mac's view shows the same either way.
  Caught up with nothing new, the follow tells its watchers alone, under the same revision, so that
  the model's revisions go on unbroken. The feed sends a phone nothing until a snapshot caught up
  came, and from then on everything, a burst the follow reads in several chunks included. The phone
  keeps its spinner meanwhile.
- **Protocol 8: the last page first.** A phone of protocol 8 is sent the last 50 entries
  (`RemoteConversation.pageSize`), with the window it was sent (`window`) and whether earlier
  entries exist (`hasEarlier`), both optional so that each end reads the other's older messages.
  `showEntries(sessionID:count:)` asks for the last `count` entries of the conversation shown: the
  feed widens that phone's window, sends it again, and keeps it for every later push until another
  conversation is shown. The window is anchored on the first entry the phone holds: what the agent
  writes widens it rather than sliding it, so nothing goes from above a reader scrolled up, and a
  request never narrows it. The window is idempotent rather than a "one page more", so a request
  repeated, or sent again after a reconnection, widens nothing twice; it stops at 2000 entries
  (`maximumWindow`), a frame holding 32 MB. A phone older than 8 is sent the last 300 entries, as
  before, and a phone sends `showEntries` only to a Mac of 8.
- **The phone asks as the reader comes near the top.** Within a screen of the top, with earlier
  entries, it asks for one page more, once until the Mac's window says it came
  (`RemoteConversationPaging`), and a small spinner tops the list. The entry that was first is put
  back where it was on screen when the earlier ones come in above it (`ConversationPrepend`): the
  scroll proxy's anchor lines up the same point of the row and of the visible area. At the end, the
  bottom anchor keeps holding the view; the end's following (#699) counts entries added after the
  last one, which entries loaded above leave last.
- **Out of scope.** The transcript is still read from its start on the Mac: the decoders need the
  whole history. Only what the phone receives, and when, changes.
