# ADR 0009: Logs of all pods in a parent

- **Status:** Accepted
- **Date:** 2026-12-02
- **Code:** `internal/engine/` (logs.go, children.go, protocol.go, server.go registration, testdata/protocol), `macos/K10s/Sources/K10sCore/` (Protocol.swift, ChildKinds.swift), `macos/K10s/Sources/K10s/` (new ParentLogsView.swift, LogsView.swift, InspectorPane.swift, WindowKeys.swift, TabModel.swift)
- **Builds on:** ADR 0002 (protocol, subscriptions), ADR 0003 (inspector, keys), ADR 0006 (object.children, levels)
- **Werkbank:** proposal #9, revision 2

## Context

Logs exist for one pod only. `l` opens the inspector's Logs tab, and only when the selected row is a pod (`WindowKeys.swift` openInspector, `InspectorPane.swift` isPod). `logs.subscribe` (`internal/engine/logs.go`) streams one pod: one container, or all containers prefixed `[container]`, batched into `lines` events every 100 ms, then `end`. To read a deployment's logs you dive into it (ADR 0006), pick a pod, press `l`, and repeat for every replica.

The engine already knows a parent's pods: `object.children` (`children.go`) turns a Deployment, StatefulSet, DaemonSet, ReplicaSet, Job or Service into a label selector on pods, and a CronJob into an owner filter on its jobs.

No design phase: the view is the existing Logs tab (`LogsView.swift`) with one segmented control and a row of pod tabs in the style of the inspector's own tab row; no new screen.

## Decision

1. **Which parents.** (question 23: also cronjobs) Deployment, StatefulSet, DaemonSet, ReplicaSet, Job and Service, whose `object.children` are pods, and CronJob, whose pods are those of its jobs (decision 3a). Not Node (dozens of unrelated pods). `K10sCore/ChildKinds.swift` gets `KindEntry.hasPodLogs` listing them.
2. **Engine: `logs.subscribeParent`.** New subscription. Params `{context, resource, namespace, name, previous, tailLines, follow, timestamps}`; the parent is named like `ObjectParams`. The engine resolves the parent's pod selector with the code of `object.children` (factored out of `children()` into a helper both call), lists the pods, and opens one log stream per pod with all its containers, reusing `Detail.read`. A kind outside decision 1, or `none: true`, answers `invalid_params` ("selects no pods"). The app sends `tailLines: 100` (per pod), not 500.
3. **Following new pods.** (question 24) With `follow: true` the engine also watches pods with that selector in the parent's namespace. A pod that reaches Running and has no stream gets one (tail 100). A pod that is deleted ends its stream. Without `follow`, only the pods listed at start.
   a. **CronJob: a second hop.** The engine lists the jobs owned by the cronjob (owner reference to its uid, as `object.children` finds them) and takes each job's pod selector from its `spec.selector`. The job controller sets that selector to one label, the job's uid (`batch.kubernetes.io/controller-uid`, or `controller-uid` on clusters before 1.27); the engine reads the key from the jobs rather than hard-coding it, and joins the uids into one `<key> in (uid1, uid2, …)` selector. While following, it also watches the namespace's jobs and keeps those owned by the cronjob; when a new run's job appears, the pod watch is restarted with the wider selector, so the next run's pods join the view. A cronjob with no jobs yet answers with an empty `pods` event and keeps waiting while following, rather than refusing.
4. **Cap.** (question 25) At most 20 pods are streamed at once, oldest first by creation time; new pods are taken as slots free up. The `pods` event (decision 5) carries the total so the app can say "Following 20 of 140 pods."
5. **Events.** The batching of `stream()` becomes per pod: every tick, one `lines` event per pod that has new lines. `Lines` gains an optional `pod` field (absent for `logs.subscribe`, so the existing view and golden files stay valid). Each line keeps the `[container]` prefix when the pod has several containers. A new `pods` event `{pods: [{name, state, error?}], total}` is sent when the set changes; `state` is `streaming` or `ended`. `end` is sent once, when every stream has stopped and the subscription is not following. Golden files for the params, `lines` with `pod`, and `pods`; mirrored in `Protocol.swift`.
6. **Keys.** `l` on a row whose kind has pod logs opens the inspector on Logs, on the tab's list and on any dive level (`openInspector` and InspectorPane's key handler check `isPod || hasPodLogs`). The inspector's Logs tab shows for those kinds too. Return keeps diving (ADR 0006).
7. **The view: `ParentLogsView`.** Same bar as `LogsView` (Follow, Previous run, Timestamps, Wrap, Find, ⌘F) minus the container picker, plus a segmented control **Combined | Per pod**; `t` switches between them while the inspector has focus.
   - **Combined:** every line in arrival order, prefixed with the pod name's last segment (the part after the last `-`, `x2k`) in faint mono, padded to one width. No colour per pod: colour is for state only (playbook). Find highlights across all lines.
   - **Per pod:** a tab row of pod names in mono (last segment, full name in the tooltip), each with a StarGlyph: live while streaming, stopped when ended, failed when its stream ended with an error. Selecting a tab shows that pod's lines without the prefix. The first tab is selected on open.
   - Buffers: combined capped at 20,000 lines as today; each pod at 5,000. Switching modes does not restart the stream; both views read the same buffers.
   - Footer: "Following 4 pods." or "Following 20 of 140 pods.", and the line count of the visible view. An ended pod's error shows in the footer while its tab is selected.
   `LogsView` keeps the single-pod case; the shared bar, footer and line styling move into a small helper both views use, so there is one implementation of styling and find.
8. **Tests.** Go, on fake clientsets with `Detail.Open` stubbed: a deployment with three pods yields `lines` tagged per pod and a `pods` event; a multi-container pod keeps the container prefix; a new pod during follow gets a stream; a deleted pod is marked ended; a cronjob with two jobs streams both jobs' pods, and a third job appearing while following adds its pods; a cronjob without jobs waits; the cap of 20 with total; unsupported kind and empty selector refused; golden files. Swift: golden files decode (old `lines` without `pod` too), `hasPodLogs` lookup, buffer caps per pod.

**Size:** 3 tickets (engine subscription and protocol, cronjob hop included; Swift protocol and keys; ParentLogsView), about 1,000 lines with tests.

## Later, not in this decision

- Logs of all pods on a node: when you reach for it.
- Merging lines by timestamp instead of arrival order: when out-of-order lines across pods mislead someone.
- A colour or glyph per pod in the combined view: only if the hyad design system gains a non-state accent for it.
- Saving the combined log to a file: when copy-paste from the view stops being enough.
- Per-container tabs inside a pod tab: when multi-container pods make the prefix hard to read.

## Consequences

- One new subscription and two additions to existing event types; no writes. Permissions: `get` on the parent, `list`/`watch` on pods (and on jobs for a cronjob) and `get` on `pods/log`, which single-pod logs and the cronjob dive already need.
- Up to 20 concurrent log requests per open view, plus one pod watch while following (and a job watch for a cronjob). The view closes them all when the inspector closes or the row changes, as single-pod logs do.
- Memory in the app: up to 20,000 + 20 × 5,000 short lines per open view.
- The protocol changes in protocol.go, the golden files and Protocol.swift together, as the playbook requires.

## Open questions for the owner

None. Question 23 (also cronjobs), 24 (follow new pods) and 25 (cap of 20) are answered and taken in.
