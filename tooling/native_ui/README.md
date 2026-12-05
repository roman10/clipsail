# Shared native UI helpers

These helpers query ordinary product accessibility and record one-shot action
claims. They do not grant app authority, launch apps, import media, establish
preservation, or prove that an action succeeded.

## Include the sources

- **iOS:** add `NativeUi.swift` to the standalone XCTest UI-test target's compile
  sources. It imports XCTest, CryptoKit and Darwin. Pass the owned
  `XCUIApplication` and current `XCTestCase` to `NativeUi(app:test:)`.
- **Android:** include `NativeUi.kt` in the observer's `androidTest` source set
  under package `dev.clipsail.nativeui`, with its existing UI Automator test
  dependency. Construct `NativeUi(device, productPackage, evidenceDirectory)`
  with the exact reviewed product package and a new owned evidence directory.

Use `lib/shared/native_ui_ids.dart` as the product identifier registry. A
`route` argument is a positive route marker such as `processingRoute`; the
queried leaf is the exact control/state identifier, including its encoded job
or queue owner. Do not substitute localized text, a different job, or the
`pending` sentinel for a known durable job. The helpers require unique matches
across accessibility roles, stable contained leaf bounds and the expected
owner marker. A marker alone is not proof of a business outcome or a current
native operation lease.

## Observe before acting

Swift `wait(_:route:actionable:timeout:enabled:)` and Kotlin
`wait(id, route, actionable, timeoutMs, enabled)` support passive observation:
use `actionable: false` with `enabled: false` for a disabled control, or
`enabled: nil` in Swift / `enabled = null` in Kotlin to observe either state.
Consequential actions require enabled, actionable controls. A disabled-state
observation never authorizes a tap.

The polling timeout does not interrupt an OS accessibility query. Root must
also bound the outer test process and retain timeout/failure observations.
Android requires the product to be the current package; Swift requires the app
to be foreground. After a durable claim, both helpers re-query the route and
leaf and recheck the expected frame immediately before issuing the action.
This reduces stale-observation races; it does not make accessibility queries,
filesystem writes and an OS-dispatched tap one atomic operation.

## Preserve one lineage across observer successors

Root supplies a stable device/product binding, lineage identifier and persistent
lineage directory **outside** every ephemeral observer-run directory.

On Android, resolve only the trusted Context-owned base (for example
`noBackupFilesDir.canonicalFile`) before constructing new lineage children.
Native Java may canonicalize `/data/user/0` to `/data/data` even when shell
`readlink` reports the former. Do not canonicalize an existing lineage leaf or
weaken the helper guard: that would hide the symlink it must reject.

1. For an explicitly new lineage only, call
   `NativeActionLedger.initializeNewLineage(...)`. Its directory must be absent;
   atomic creation refuses existing directories, including partial failures.
2. For every successor, use the ordinary `NativeActionLedger(...)` initializer.
   It requires the existing exact manifest. A missing or changed ledger is a
   refusal, not permission to initialize another one. Preserve the directory,
   manifest and claims alongside the lineage evidence.
3. Use a stable `episode` for one particular operation, such as one inbound
   delivery's Send or one job's particular Save attempt. Do not use an observer
   run UUID or one episode for an entire multi-action journey. The episode key
   blocks a second claim even when its action string changes.
4. `tapOnce` / `clickOnce` durably claim **before** issuing the action. A claim
   that throws, an uncertain tap, missing outcome evidence, and a verified
   completed claim all remain blocked. Never retry by changing the episode,
   action, lineage or directory. Retain failures and stop for adjudication.

`recordVerifiedOutcome` only appends a reference to independently retained
positive evidence. It neither verifies that evidence nor unlocks the claim.
Root must serialize ownership of the lineage and protect it from replacement
or deletion while an observer holds a ledger instance.

## System UI boundary

These current helpers control the owned **product** only. A system picker,
share sheet or provider becomes a different foreground owner; product helpers
must refuse it. Normal system Save/Send actions require separate reviewed
provider controls, exact system-owner/state checks and their own stable episode
claims. Do not weaken the product package/foreground checks, query a covered
product control, or call a raw tap to bypass the ledger.

## Validation status

On 24 October, Root verified Swift helper/iOS test typechecking and Kotlin
helper/observer compilation against the pinned local SDKs. All five filesystem
ledger tests in `NativeActionLedgerTests.swift` execute successfully on the Mac;
these tests use project `.build` TMPDIR and launch no app or device. Records are
retained under canonical `.build/phase2-shared-native-compile-20261024-002/`,
`.build/phase2-shared-ledger-host-20261024-001/` and
`.build/phase2-shared-android-observer-compile-20261024-001/`.

Android includes the shared Kotlin sources only in its `androidTest` source set.
`NativeUiSmokeTests` is disabled without explicit Root artifact/device/source and
current route/control bindings; it never launches or taps the app. It writes a
new target-owned external observation directory, so preservation must account
for that declared output. `NativeActionLedgerInstrumentationTests` additionally
requires explicit filesystem-test authorization and retains new synthetic
fixtures only under `cache/native-ui-ledger-validation/`. On the source-bound `1b049c9` Android product, passive Library/Queue-tab smoke
passes. All five Android ledger tests pass after a TEST-only trusted-cache-base
canonicalization fix; the APP and strict helper guard remain unchanged. The
original failed run is retained. Records are B `current-shared-controls-passive-library-001/`
and `current-shared-controls-native-ledger-002/`, with the TEST-only compile
under canonical `.build/phase2-current-functional-pro-debug-20261024/test-fixture-canonical-base-001/`.
These checks grant no historical action outcome or complete feature acceptance;
iOS native smoke remains pending.

A passive native smoke check against the exact compiled product, identifiers
and shared helpers is mandatory before a consequential journey. Keep its
source/product bindings and original failures. No native pass or preservation
acceptance is established by this README or by host semantics tests.

## Cupertino tab identifier limit

`NativeUiIds.queueTab` identifies the actionable Material/Android Queue tab.
The pinned `CupertinoTabBar` exposes `BottomNavigationBarItem` without an API to
assign the identifier to its SDK-owned tab action node. Tagging its icon creates
a separate, nonactionable identifier node, so the product keeps the original
Cupertino tab semantics and does **not** publish that Queue-tab identifier on
iOS. Host checks still verify the ordinary tab's label, tap and selected state.

The Library, Queue, Processing, Result, Details, Source, Setup and sample route
markers and their identified product controls remain available as implemented.
An iOS passive smoke starts from an independently established ordinary route;
it must not infer a Queue-tab identifier or use a custom navigation rewrite or
an accessibility ancestor heuristic to manufacture one. CP3's real navigation
and concurrency acceptance remains required; this is an identifier limitation,
not a functional deferral.

## Current navigation proof and live checkpoints

Source `5b250f4` Android APP `1a880596…` passes task-first Library → Source →
Imported copies → Close through these shared helpers and persistent claims.
Both receipt-specific row IDs are observed without choosing either copy.
B `current-shared-navigation-native-001/` retains native 1/0/0, 18.479 seconds,
three navigation calls and zero Review/import/provider/Start/Save/Send actions.
Append is unavailable in that new process until an explicit source is selected;
this smoke does not invent that selection or qualify CP3's fixture.

Use `scripts/phase2_native_commands.py` for new bounded native command receipts.
Its live source-bound `startedNs` means the host opened the command before spawn,
not a device timestamp, native pass, process drainage or ownership proof.
Live audit captures use their own successful retained terminal and Store record.
The shared preservation library keeps observed USTAR facts separate from full
snapshots and verifies an explicitly declared subtree from the original stream.
Unsupported outside nodes remain raw and unqualified; old failures remain intact.

Host readiness reads use `scripts/phase2_native_observation.py`. Android
`exec-out` can return exit zero with remote errors in stdout: exit status or file
existence alone is insufficient. Require two equal valid JSON bodies, then the
exact expected stage and product/operation binding. Poll only passive reads;
never repeat a producer action on pending/invalid observation. The retained CP3
picker boundary validates copy Review and append controls, but its preservation
refusal does not authorize selecting the file or repeating consumed claims.

iOS Library/task passive smoke passes on the fresh functional Debug app using
the same retained process after the original cold-attach refusal. Independently
confirm the app is running before constructing a continuation observer; retain
native foreground/route proof. Host PID evidence never replaces those checks.

`reveal` requires an explicit direction and bounded swipe count, a positive
current route marker and exactly one actual native ScrollView contained in the
app viewport. A route marker may be a title, so it is not treated as the page's
geometry. `adjustSliderOnce` requires an actual Slider and durable operation
claim before its public best-effort action, with another owner/frame check after
fsync. The caller must verify mapped position/readback before completing the
claim. Neither helper launches, activates, guesses an ancestor or retries a
producer. Actual AX mapping remains an adoption gate after compilation.

## Source-sized control fragments

On the current iOS Source page, native AX exposed Continue as a hittable
342×7-point fragment although the product FilledButton minimum is 48×52.
Hittability and viewport containment alone therefore do not prove the full
control is revealed. `wait`, `tapOnce` and `reveal` accept optional
`minimumSize: CGSize = .zero`; callers bind this per-control value from the
actual source/style and mapping, rather than guessing it from the clipped AX
frame. Zero keeps existing callers' geometry contract. Minimum dimensions must
be finite/nonnegative and are checked without size tolerance. Existing half-point
AX rounding tolerance applies only to viewport containment.

Pass the same minimum to both reveal and tapOnce. Wait requires stable fully
contained geometry meeting the minimum. Tap rechecks that minimum before the
durable claim and after its fsync; a later refusal leaves the claim consumed.
Reveal may scroll to enlarge a contained but undersized fragment only when the
caller expects enabled=true and the actual fragment is enabled and hittable.
A disabled/covered visible target never authorizes that scroll. Actual unique
ScrollView/foreground/current-route/stable geometry guards and bounded swipe
budget remain required; no coordinate tap or clipping-based fallback is added.
Slider action and ledger semantics are unchanged.

`NativeUiGeometryTests.swift` exercises the actual 7-vs-52 fragment, full minimum,
width/height boundaries, invalid minimum values and viewport containment as pure
host XCTest cases. Root extracts the exact `NativeUiGeometry` source fragment
for the Mac host executable and separately typechecks the complete helper for
iOS. Invalid/nonfinite/zero-size viewports are refused before rounding expansion;
frame components must also be finite. These tests do not fake XCUI elements or
qualify a native gesture.
Root must typecheck/build this TEST helper successor and inspect the actual
native ScrollView/control geometry before adoption. Helper-only changes require
a new observer compile/source binding, not a product APP rebuild.

## Bounded Setup reveal adoption

A present undersized target may choose swipe direction only from its observed
intersection at exactly one actual ScrollView edge: bottom→up or top→down.
Interior, horizontally undersized, disabled/covered or ambiguous targets refuse.
Missing/lazy-zero targets alone use the caller's bounded search direction;
a failed full-target wait never authorizes missing-target recovery. Requery
foreground, route, unique actual owner and target geometry before every gesture.
The maximum swipe budget is unchanged; public `swipeUp/Down(velocity: .slow)`
replaces default velocity. This is no guarantee about inertia or every page.

The current iOS Setup adoption uses helper `83ee5c50…` and canonical
`phase2-current-ios-functional-pro-20261024/cp4-reveal-validation-003/verification.json`
SHA `e30c85b6bccc62498a210178a711d9b086f7a61c4ba66c661293614ffb21130d`.
Four read-only reveals pass native 1/0/0 with fully contained Higher quality,
horizontal/vertical flip, then Higher quality, all enabled/hittable and
selected=false. Zero taps or new ledger claims; all six existing claims remain
exact. Original reveal failures stay retained. This adopts those reveal controls,
not quality selection, Slider actions, sample generation or CP4 completion.

Refusals retain up to twenty sequential predicate observations and a bounded
128 KiB JSON attachment, alongside AX capture. Fields omitted by short-circuit
evaluation are absent, not inferred; the trace is not an atomic AX snapshot.

## Same-lifetime retention checkpoint

`NativeUiCheckpoint.swift` implements a bounded request/permit protocol without
app actions. Its caller supplies positive foreground/route witnesses and retains
the exact permit bytes. The directory descriptor and identity remain bound
through exclusive request creation and no-follow permit reads. A mismatched,
malformed, stale or missing permit refuses Return; no action is replayed.
`NativeUiCheckpointProtocolTests.swift` passes five host filesystem cases.
The same source compiled in observer-build-013; no native sample or Return has
run through it yet. A handler must retain and verify the real middle snapshot
and media under the existing writer before issuing a permit. Do not call a
second non-reentrant Store writer from that handler.
