// Package engine implements the k10s engine protocol: newline-delimited JSON
// over stdio between the app and the engine (ADR 0002, decision 1).
//
// This file is the single definition of the wire format; the Swift app mirrors
// it in Protocol.swift and decodes the golden files in testdata/protocol.
// A line with an "id" is a request or a response, a line with a "sub" is a
// subscription event.
package engine

import "encoding/json"

// Request methods.
const (
	MethodContextsList      = "contexts.list"
	MethodContextsWatch     = "contexts.watch"
	MethodResourcesList     = "resources.list"
	MethodTableSubscribe    = "table.subscribe"
	MethodOverviewSubscribe = "overview.subscribe"
	MethodObjectYAML        = "object.yaml"
	MethodObjectDescribe    = "object.describe"
	MethodObjectEvents      = "object.events"
	MethodObjectChildren    = "object.children"
	MethodPodContainers     = "pod.containers"
	MethodLogsSubscribe     = "logs.subscribe"
	MethodLogsParent        = "logs.subscribeParent"
	MethodObjectDelete      = "object.delete"
	MethodWorkloadScale     = "workload.scale"
	MethodWorkloadRestart   = "workload.restart"
	MethodObjectReplace     = "object.replace"
	MethodUnsubscribe       = "unsubscribe"
)

// Event names, carried in Event.Event.
const (
	EventContextsChanged = "contexts.changed" // contexts.watch: data is ContextsChanged
	EventSnapshot        = "snapshot"         // table.subscribe: data is Snapshot
	EventUpsert          = "upsert"           // table.subscribe: data is Upsert
	EventDelete          = "delete"           // table.subscribe: data is Delete
	EventContextState    = "context.state"    // table.subscribe: data is ContextStateChange
	EventForbidden       = "forbidden"        // table.subscribe: data is Forbidden
	EventLines           = "lines"            // logs.subscribe, logs.subscribeParent: data is Lines
	EventEnd             = "end"              // logs.subscribe, logs.subscribeParent: data is End
	EventPods            = "pods"             // logs.subscribeParent: data is Pods
	EventSummary         = "summary"          // overview.subscribe: data is Summary
)

// Error codes.
const (
	CodeNotImplemented = "not_implemented"
	CodeUnknownMethod  = "unknown_method"
	CodeInvalidParams  = "invalid_params"
	CodeInternal       = "internal"
	CodeForbidden      = "forbidden" // the API server answered 403
	CodeConflict       = "conflict"  // the API server answered 409
)

// Request is a call from the app. It gets exactly one Response with the same ID.
type Request struct {
	ID     string          `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params,omitempty"`
}

// Response answers one Request: Result on success, Error on failure, never both.
type Response struct {
	ID     string          `json:"id"`
	Result json.RawMessage `json:"result,omitempty"`
	Error  *Error          `json:"error,omitempty"`
}

// Error is a failed request: a stable machine code and a human message.
type Error struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

// Event is pushed by the engine for a subscription until it is unsubscribed.
type Event struct {
	Sub   string          `json:"sub"`
	Event string          `json:"event"`
	Data  json.RawMessage `json:"data"`
}

// Empty is the result of requests that return nothing: {}.
type Empty struct{}

// SubscribeResult is the result of every subscribing request; its Sub tags the
// subscription's events and is passed to unsubscribe.
type SubscribeResult struct {
	Sub string `json:"sub"`
}

// UnsubscribeParams are the params of unsubscribe (result: Empty). Unsubscribing
// an unknown or finished subscription is not an error.
type UnsubscribeParams struct {
	Sub string `json:"sub"`
}

// ContextInfo describes one kubeconfig context.
type ContextInfo struct {
	Name      string `json:"name"`
	Cluster   string `json:"cluster"`
	User      string `json:"user"`
	Namespace string `json:"namespace"`
	Current   bool   `json:"current"`
}

// ContextsListResult is the result of contexts.list (no params).
type ContextsListResult struct {
	Contexts []ContextInfo `json:"contexts"`
}

// ContextsChanged is the data of a contexts.changed event, sent after
// contexts.watch (no params, result SubscribeResult) when kubeconfig changes.
type ContextsChanged struct {
	Contexts []ContextInfo `json:"contexts"`
}

// ResourcesListParams are the params of resources.list.
type ResourcesListParams struct {
	Context string `json:"context"`
}

// ResourceKind is one listable kind from discovery.
type ResourceKind struct {
	Group      string   `json:"group,omitempty"` // empty for the core group
	Version    string   `json:"version"`
	Kind       string   `json:"kind"`
	Plural     string   `json:"plural"`
	ShortNames []string `json:"shortNames,omitempty"`
	Namespaced bool     `json:"namespaced"`
}

// ResourcesListResult is the result of resources.list.
type ResourcesListResult struct {
	Resources []ResourceKind `json:"resources"`
}

// ResourceRef names a kind by group, version and plural.
type ResourceRef struct {
	Group   string `json:"group,omitempty"` // empty for the core group
	Version string `json:"version"`
	Plural  string `json:"plural"`
}

// TableSubscribeParams are the params of table.subscribe (result SubscribeResult).
// The namespace is Namespace, or every namespace when AllNamespaces is true.
type TableSubscribeParams struct {
	Contexts      []string    `json:"contexts"`
	Resource      ResourceRef `json:"resource"`
	Namespace     string      `json:"namespace,omitempty"`
	AllNamespaces bool        `json:"allNamespaces,omitempty"`
	LabelSelector string      `json:"labelSelector,omitempty"`
	// FieldSelector goes to the API server like LabelSelector. OwnerUID keeps
	// the rows whose object has an owner reference with that uid.
	FieldSelector string `json:"fieldSelector,omitempty"`
	OwnerUID      string `json:"ownerUID,omitempty"`
}

// Health is the state behind a row's star glyph.
type Health string

// Health values.
const (
	HealthOK       Health = "ok"
	HealthPending  Health = "pending"
	HealthDegraded Health = "degraded"
	HealthFailed   Health = "failed"
	HealthStopped  Health = "stopped"
	HealthNone     Health = "none"
)

// Row is one object in a table: its identity, the server-printed cells in
// column order, and its health.
type Row struct {
	Context   string   `json:"context"`
	Namespace string   `json:"namespace,omitempty"` // empty for cluster-scoped kinds
	Name      string   `json:"name"`
	UID       string   `json:"uid"`
	Cells     []string `json:"cells"`
	Health    Health   `json:"health"`

	facts *rowFacts // engine-internal, for the overview; never sent
}

// Column is one table column as printed by the API server.
type Column struct {
	Name     string `json:"name"`
	Priority int    `json:"priority,omitempty"` // above 0: shown only in the wide view, as kubectl does
}

// Snapshot is the data of a snapshot event: the full table, sent first and
// again whenever the columns change.
type Snapshot struct {
	Columns []Column `json:"columns"`
	Rows    []Row    `json:"rows"`
}

// Upsert is the data of an upsert event: a row added or changed.
type Upsert struct {
	Row Row `json:"row"`
}

// Delete is the data of a delete event: the identity of the removed row.
type Delete struct {
	Context   string `json:"context"`
	Namespace string `json:"namespace,omitempty"`
	Name      string `json:"name"`
	UID       string `json:"uid"`
}

// ContextState is the connection state of a context.
type ContextState string

// ContextState values.
const (
	StateConnecting   ContextState = "connecting"
	StateLive         ContextState = "live"
	StateUnreachable  ContextState = "unreachable"
	StateUnauthorized ContextState = "unauthorized"
)

// ContextStateChange is the data of a context.state event.
type ContextStateChange struct {
	Context string       `json:"context"`
	State   ContextState `json:"state"`
	Error   string       `json:"error,omitempty"`   // set for unreachable and unauthorized
	Version string       `json:"version,omitempty"` // set for live: the cluster's gitVersion from /version
}

// PodContainersParams are the params of pod.containers.
type PodContainersParams struct {
	Context   string `json:"context"`
	Namespace string `json:"namespace"`
	Name      string `json:"name"`
}

// PodContainersResult is the result of pod.containers: the container names
// from the pod spec, in spec order, and each container's status (regular
// containers first, then init containers); all lists are always present.
type PodContainersResult struct {
	Containers     []string          `json:"containers"`
	InitContainers []string          `json:"initContainers"`
	Statuses       []ContainerStatus `json:"statuses"`
}

// ContainerStatus is one container's image, readiness, state and restarts.
// State is the kubectl word: Running, Waiting: <reason>, Terminated: <reason>.
type ContainerStatus struct {
	Name     string `json:"name"`
	Init     bool   `json:"init,omitempty"`
	Image    string `json:"image"`
	Ready    bool   `json:"ready"`
	State    string `json:"state"`
	Restarts int    `json:"restarts"`
}

// ObjectParams are the params of object.yaml, object.describe and object.children.
type ObjectParams struct {
	Context   string      `json:"context"`
	Resource  ResourceRef `json:"resource"`
	Namespace string      `json:"namespace,omitempty"`
	Name      string      `json:"name"`
}

// TextResult is the result of object.yaml and object.describe.
type TextResult struct {
	Text string `json:"text"`
}

// ChildrenResult is the result of object.children: the table.subscribe filters
// that list a parent's children. Namespace is the parent's, or empty for every
// namespace. None is true when the parent selects nothing (no selector), so the
// app must not subscribe: an empty selector would list everything.
type ChildrenResult struct {
	Resource      ResourceRef `json:"resource"`
	Namespace     string      `json:"namespace,omitempty"`
	LabelSelector string      `json:"labelSelector,omitempty"`
	FieldSelector string      `json:"fieldSelector,omitempty"`
	OwnerUID      string      `json:"ownerUID,omitempty"`
	None          bool        `json:"none,omitempty"`
}

// ObjectEventsParams are the params of object.events.
type ObjectEventsParams struct {
	Context   string `json:"context"`
	Namespace string `json:"namespace,omitempty"`
	UID       string `json:"uid"` // uid of the involved object
}

// ObjectEvent is one Kubernetes event.
type ObjectEvent struct {
	Type     string `json:"type"` // Normal or Warning
	Reason   string `json:"reason"`
	Message  string `json:"message"`
	Count    int    `json:"count"`
	LastSeen string `json:"lastSeen"` // RFC 3339
}

// ObjectEventsResult is the result of object.events, newest first.
type ObjectEventsResult struct {
	Events []ObjectEvent `json:"events"`
}

// LogsSubscribeParams are the params of logs.subscribe (result SubscribeResult).
// The app sends every field explicitly: TailLines 500 and Follow true are its
// defaults; TailLines 0 means all lines. Container is required for a pod with
// several containers unless AllContainers is true, which prefixes each line
// with the container name.
type LogsSubscribeParams struct {
	Context       string `json:"context"`
	Namespace     string `json:"namespace"`
	Pod           string `json:"pod"`
	Container     string `json:"container,omitempty"`
	AllContainers bool   `json:"allContainers,omitempty"`
	Previous      bool   `json:"previous,omitempty"`
	TailLines     int    `json:"tailLines"`
	Follow        bool   `json:"follow"`
	Timestamps    bool   `json:"timestamps,omitempty"`
}

// LogsParentParams are the params of logs.subscribeParent (result
// SubscribeResult): the logs of every pod of a parent, named like
// ObjectParams. Parents: apps deployments, statefulsets, daemonsets and
// replicasets, batch jobs and cronjobs (the pods of its jobs), core services.
// TailLines is per pod (0 means all lines). With Follow the engine also
// streams pods that start running later and ends the streams of deleted pods.
// At most 20 pods are streamed at once, oldest first.
type LogsParentParams struct {
	Context    string      `json:"context"`
	Resource   ResourceRef `json:"resource"`
	Namespace  string      `json:"namespace"`
	Name       string      `json:"name"`
	Previous   bool        `json:"previous,omitempty"`
	TailLines  int         `json:"tailLines"`
	Follow     bool        `json:"follow"`
	Timestamps bool        `json:"timestamps,omitempty"`
}

// Lines is the data of a lines event: a batch of log lines, at most one per
// 100 ms (per pod for logs.subscribeParent). Pod names the pod for
// logs.subscribeParent and is absent for logs.subscribe. Lines of a pod with
// several containers are prefixed "[container] ".
type Lines struct {
	Pod   string   `json:"pod,omitempty"`
	Lines []string `json:"lines"`
}

// Pods is the data of a pods event of logs.subscribeParent, sent whenever the
// set of streamed pods or a state changes. Pods lists the pods that have or
// had a stream, in the order their streams started. Total is the number of
// pods the parent currently selects, which may exceed the streamed ones.
type Pods struct {
	Pods  []PodLog `json:"pods"`
	Total int      `json:"total"`
}

// PodLog is one pod's stream: State is "streaming" or "ended". Error is set
// when the stream ended because of a failure.
type PodLog struct {
	Name  string `json:"name"`
	State string `json:"state"`
	Error string `json:"error,omitempty"`
}

// End is the data of an end event: the log stream finished. Error is set when
// it ended because of a failure.
type End struct {
	Error string `json:"error,omitempty"`
}

// Forbidden is the data of a forbidden event: the API server refused (403) to
// list or watch the kind for this subscription's context. The context stays
// live; the other contexts of the subscription are unaffected.
type Forbidden struct {
	Context string `json:"context"`
	Message string `json:"message"`
}

// ScaleParams are the params of workload.scale (result Empty): Deployment,
// StatefulSet or ReplicaSet.
type ScaleParams struct {
	Context   string      `json:"context"`
	Resource  ResourceRef `json:"resource"`
	Namespace string      `json:"namespace,omitempty"`
	Name      string      `json:"name"`
	Replicas  int         `json:"replicas"`
}

// ReplaceParams are the params of object.replace. The YAML's resourceVersion
// is sent as is: the server answers conflict when the object has changed.
type ReplaceParams struct {
	Context   string      `json:"context"`
	Resource  ResourceRef `json:"resource"`
	Namespace string      `json:"namespace,omitempty"`
	Name      string      `json:"name"`
	YAML      string      `json:"yaml"`
}

// ReplaceResult is the result of object.replace.
type ReplaceResult struct {
	ResourceVersion string `json:"resourceVersion"`
}

// OverviewSubscribeParams are the params of overview.subscribe (result
// SubscribeResult). Each context gets summary events: the first as soon as
// its data is in (or its state is known failing), then at most one every 5 s
// and only when it changed.
type OverviewSubscribeParams struct {
	Contexts []string `json:"contexts"`
}

// Summary is the data of a summary event: one context's overview. An
// unreachable or unauthorized context carries only Context, State, Error and
// MetricsAvailable (false); the figures are left out.
type Summary struct {
	Context          string       `json:"context"`
	State            ContextState `json:"state"`
	Error            string       `json:"error,omitempty"`
	Version          string       `json:"version,omitempty"` // the cluster's gitVersion
	MetricsAvailable bool         `json:"metricsAvailable"`  // metrics-server answered
	*SummaryFigures               // nil for a failing context
}

// SummaryFigures are a live context's counts, from the shared watches of
// pods, nodes, deployments, statefulsets, daemonsets and Warning events (all
// namespaces) and from node metrics.
type SummaryFigures struct {
	NodesReady          int   `json:"nodesReady"`
	NodesTotal          int   `json:"nodesTotal"`
	CPUUsedMilli        int64 `json:"cpuUsedMilli"`        // 0 without metrics
	CPUAllocatableMilli int64 `json:"cpuAllocatableMilli"` // sum of node status.allocatable
	MemUsedBytes        int64 `json:"memUsedBytes"`        // 0 without metrics
	MemAllocatableBytes int64 `json:"memAllocatableBytes"`
	PodsRunning         int   `json:"podsRunning"` // phase Running
	PodsTotal           int   `json:"podsTotal"`
	PodCapacity         int64 `json:"podCapacity"`  // sum of node status.allocatable.pods
	PodsFailing         int   `json:"podsFailing"`  // pods with health failed
	PodsDegraded        int   `json:"podsDegraded"` // pods with health degraded
	// WorkloadsNotReady counts deployments, statefulsets and daemonsets whose
	// health is pending or degraded (stopped counts as ready).
	WorkloadsNotReady int            `json:"workloadsNotReady"`
	WorkloadsTotal    int            `json:"workloadsTotal"`
	WarningsLastHour  int            `json:"warningsLastHour"` // Warning events last seen in the last 60 min
	TopNodes          []TopNode      `json:"topNodes"`         // at most 5: busiest by max(CPU %, memory %), or by name without metrics
	RecentWarnings    []WarningEvent `json:"recentWarnings"`   // at most 10 from the last hour, newest first
}

// TopNode is one of a summary's busiest nodes. The percentages are of the
// node's allocatable and absent without metrics.
type TopNode struct {
	Name       string `json:"name"`
	Ready      bool   `json:"ready"`
	CPUPercent *int   `json:"cpuPercent,omitempty"`
	MemPercent *int   `json:"memPercent,omitempty"`
}

// WarningEvent is one Warning event of a summary.
type WarningEvent struct {
	LastSeen  string `json:"lastSeen"` // RFC 3339: lastTimestamp, else eventTime, else creation
	Reason    string `json:"reason"`
	Message   string `json:"message"`
	Object    string `json:"object"` // Kind/name of the involved object
	Namespace string `json:"namespace,omitempty"`
	Count     int    `json:"count"`
}
