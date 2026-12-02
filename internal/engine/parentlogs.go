package engine

import (
	"context"
	"encoding/json"
	"slices"
	"sort"
	"sync"
	"time"

	batchv1 "k8s.io/api/batch/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/labels"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/selection"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/watch"
	"k8s.io/client-go/kubernetes"
)

// logParentMax is the most pods logs.subscribeParent streams at once.
// Variables so tests can shrink them.
var (
	logParentMax = 20
	watchRetry   = time.Second // wait before reopening a watch that failed to open
)

// logsParent starts logs.subscribeParent (ADR 0009): the logs of every pod
// of a parent, one stream per pod.
func (d *Detail) logsParent(ctx context.Context, raw json.RawMessage) (func(Emit), error) {
	var p LogsParentParams
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	if p.Context == "" || p.Namespace == "" || p.Name == "" || p.Resource.Version == "" || p.Resource.Plural == "" || p.TailLines < 0 {
		return nil, invalid("context, resource.version, resource.plural, namespace and name are required, tailLines must not be negative")
	}
	kind := p.Resource.Group + "/" + p.Resource.Plural
	switch kind {
	case "apps/deployments", "apps/statefulsets", "apps/daemonsets", "apps/replicasets", "batch/jobs", "/services", "batch/cronjobs":
	default:
		return nil, invalid("%s has no pod logs", p.Resource.Plural)
	}
	cn, err := d.Conns.Get(ctx, p.Context)
	if err != nil {
		return nil, err
	}
	dc, err := d.dynamic(cn.Config)
	if err != nil {
		return nil, err
	}
	cs, err := d.clientset(cn.Config)
	if err != nil {
		return nil, err
	}
	gvr := schema.GroupVersionResource{Group: p.Resource.Group, Version: p.Resource.Version, Resource: p.Resource.Plural}
	obj, err := dc.Resource(gvr).Namespace(p.Namespace).Get(ctx, p.Name, metav1.GetOptions{})
	if err != nil {
		return nil, err
	}
	r := &parentLogs{d: d, cs: cs, p: p, pods: map[string]*podLog{}, jobs: map[string]bool{},
		lines: make(chan podLine), done: make(chan podDone), events: make(chan watchEvent)}
	if kind == "batch/cronjobs" {
		r.cronUID = obj.GetUID()
	} else {
		s, err := podSelector(kind, obj)
		if err != nil {
			return nil, err
		}
		if s == "" {
			return nil, invalid("%s %s selects no pods", p.Resource.Plural, p.Name)
		}
		if r.sel, err = labels.Parse(s); err != nil {
			return nil, err
		}
	}
	return func(emit Emit) { r.run(ctx, emit) }, nil
}

// parentLogs is one logs.subscribeParent. Its fields are owned by run's
// goroutine; stream and watch goroutines only send on the channels.
type parentLogs struct {
	d  *Detail
	cs kubernetes.Interface
	p  LogsParentParams

	cronUID types.UID       // set for a cronjob
	jobKey  string          // cronjob: the label key of its jobs' selectors
	jobs    map[string]bool // cronjob: selector values (job uids) taken
	sel     labels.Selector // the pods; nil while a cronjob has no jobs

	pods    map[string]*podLog // by name: pods selected, and pods that had a stream
	started []*podLog          // in the order their streams started
	active  int

	podGen       int // generation of the pod watch, to ignore a replaced one closing
	stopPodWatch context.CancelFunc

	lines  chan podLine
	done   chan podDone
	events chan watchEvent
	wg     sync.WaitGroup
}

type podLog struct {
	pod    *corev1.Pod
	gone   bool   // deleted, or no longer selected
	state  string // "" (no stream yet), "streaming" or "ended"
	err    string
	cancel context.CancelFunc
}

type podLine struct {
	pl   *podLog
	line string
}

type podDone struct {
	pl  *podLog
	err error
}

type watchEvent struct {
	pods   bool // a pod watch, else the job watch
	gen    int
	ev     watch.Event
	closed bool
}

func (r *parentLogs) run(ctx context.Context, emit Emit) {
	ctx, cancel := context.WithCancel(ctx)
	defer r.wg.Wait() // every stream and watch goroutine has returned
	defer cancel()
	send := func(event string, data any) {
		if ctx.Err() == nil {
			emit(event, data)
		}
	}
	fail := func(err error) { send(EventEnd, End{Error: redact(err.Error())}) }

	if r.cronUID != "" {
		if err := r.listJobs(ctx); err != nil {
			fail(err)
			return
		}
	}
	if r.sel != nil {
		if err := r.listPods(ctx); err != nil {
			fail(err)
			return
		}
	}
	r.schedule(ctx)
	send(EventPods, r.state())

	// Per-pod batches; a pod has an entry in batches exactly when it is in
	// order, the pods with lines since the last tick in arrival order.
	batches := map[*podLog][]string{}
	var order []*podLog
	flush := func(pl *podLog) {
		if b := batches[pl]; len(b) > 0 {
			send(EventLines, Lines{Pod: pl.pod.Name, Lines: b})
			batches[pl] = nil
		}
	}
	flushAll := func() {
		for _, pl := range order {
			flush(pl)
		}
		clear(batches)
		order = order[:0]
	}
	tick := time.NewTicker(logFlushInterval)
	defer tick.Stop()
	for {
		if !r.p.Follow && r.active == 0 {
			flushAll()
			send(EventEnd, End{})
			return
		}
		select {
		case l := <-r.lines:
			if _, ok := batches[l.pl]; !ok {
				order = append(order, l.pl)
			}
			batches[l.pl] = append(batches[l.pl], l.line)
			if len(batches[l.pl]) >= logBatchSize {
				flush(l.pl)
			}
		case dn := <-r.done:
			flush(dn.pl) // its lines come before its end
			dn.pl.state = "ended"
			if dn.err != nil {
				dn.pl.err = redact(dn.err.Error())
			}
			r.active--
			r.schedule(ctx)
			send(EventPods, r.state())
		case ev := <-r.events:
			changed := r.handle(ctx, ev)
			if r.schedule(ctx) || changed {
				send(EventPods, r.state())
			}
		case <-tick.C:
			flushAll()
		case <-ctx.Done():
			return
		}
	}
}

// state is the data of the pods event.
func (r *parentLogs) state() Pods {
	out := Pods{Pods: []PodLog{}}
	for _, pl := range r.started {
		out.Pods = append(out.Pods, PodLog{Name: pl.pod.Name, State: pl.state, Error: pl.err})
	}
	for _, pl := range r.pods {
		if !pl.gone {
			out.Total++
		}
	}
	return out
}

// handle applies one watch event and reports whether the pods event changes.
func (r *parentLogs) handle(ctx context.Context, ev watchEvent) bool {
	switch {
	case ev.closed && ev.pods:
		if ev.gen == r.podGen {
			return r.listPods(ctx) == nil
		}
	case ev.closed:
		return r.listJobs(ctx) == nil
	case ev.ev.Type == watch.Deleted:
		if pod, ok := ev.ev.Object.(*corev1.Pod); ok {
			return r.remove(pod.Name)
		}
	case ev.ev.Type == watch.Added || ev.ev.Type == watch.Modified:
		switch o := ev.ev.Object.(type) {
		case *corev1.Pod:
			return r.update(o)
		case *batchv1.Job:
			// A new run: widen the pod selector and restart the pod watch.
			if r.addJob(o) {
				return r.listPods(ctx) == nil
			}
		}
	}
	return false
}

// listJobs takes the selectors of the cronjob's jobs and, while following,
// (re)opens the job watch first so no job is missed. It restarts the pod
// watch when the selector widened after the start.
func (r *parentLogs) listJobs(ctx context.Context) error {
	jobs := r.cs.BatchV1().Jobs(r.p.Namespace)
	if r.p.Follow {
		r.watch(ctx, false, 0, func(ctx context.Context) (watch.Interface, error) { return jobs.Watch(ctx, metav1.ListOptions{}) })
	}
	list, err := jobs.List(ctx, metav1.ListOptions{})
	if err != nil {
		return err
	}
	widened := false
	for i := range list.Items {
		widened = r.addJob(&list.Items[i]) || widened
	}
	if widened && r.stopPodWatch != nil {
		return r.listPods(ctx)
	}
	return nil
}

// addJob takes the pod selector of a job owned by the cronjob and reports
// whether the pod selector widened. The job controller selects a job's pods
// with one label holding the job's uid (batch.kubernetes.io/controller-uid,
// controller-uid before Kubernetes 1.27); the key is read from the jobs.
func (r *parentLogs) addJob(j *batchv1.Job) bool {
	owned := false
	for _, o := range j.OwnerReferences {
		owned = owned || o.UID == r.cronUID
	}
	if !owned || j.Spec.Selector == nil {
		return false
	}
	ml := j.Spec.Selector.MatchLabels
	if r.jobKey == "" && len(ml) == 1 {
		for k := range ml {
			r.jobKey = k
		}
	}
	v, ok := ml[r.jobKey]
	if !ok || r.jobs[v] {
		return false
	}
	r.jobs[v] = true
	var vals []string
	for v := range r.jobs {
		vals = append(vals, v)
	}
	req, err := labels.NewRequirement(r.jobKey, selection.In, vals)
	if err != nil {
		delete(r.jobs, v)
		return false
	}
	r.sel = labels.NewSelector().Add(*req)
	return true
}

// listPods lists the selected pods and, while following, (re)starts the pod
// watch first so no pod is missed. Pods missing from the list are gone.
func (r *parentLogs) listPods(ctx context.Context) error {
	opts := metav1.ListOptions{LabelSelector: r.sel.String()}
	pods := r.cs.CoreV1().Pods(r.p.Namespace)
	if r.p.Follow {
		if r.stopPodWatch != nil {
			r.stopPodWatch()
		}
		var wctx context.Context
		wctx, r.stopPodWatch = context.WithCancel(ctx)
		r.podGen++
		r.watch(wctx, true, r.podGen, func(ctx context.Context) (watch.Interface, error) { return pods.Watch(ctx, opts) })
	}
	list, err := pods.List(ctx, opts)
	if err != nil {
		return err
	}
	seen := map[string]bool{}
	for i := range list.Items {
		r.update(&list.Items[i])
		seen[list.Items[i].Name] = true
	}
	for name := range r.pods {
		if !seen[name] {
			r.remove(name)
		}
	}
	return nil
}

// update records a listed or watched pod and reports whether the total changed.
func (r *parentLogs) update(pod *corev1.Pod) bool {
	if !r.sel.Matches(labels.Set(pod.Labels)) { // fakes ignore watch selectors
		return r.remove(pod.Name)
	}
	pl := r.pods[pod.Name]
	if pl != nil && pl.gone && pl.state == "ended" { // a new pod with the old name
		r.started = slices.DeleteFunc(r.started, func(x *podLog) bool { return x == pl })
		pl = nil
	}
	if pl == nil {
		r.pods[pod.Name] = &podLog{pod: pod}
		return true
	}
	pl.pod = pod
	return false
}

// remove marks a pod gone, ending its stream, and reports whether the total changed.
func (r *parentLogs) remove(name string) bool {
	pl := r.pods[name]
	if pl == nil || pl.gone {
		return false
	}
	pl.gone = true
	switch pl.state {
	case "":
		delete(r.pods, name)
	case "streaming":
		pl.cancel() // its done arrives with no error
	}
	return true
}

// schedule starts streams, oldest pods first, while slots are free, and
// reports whether it started any. While following, a pod waits until it has
// left Pending.
func (r *parentLogs) schedule(ctx context.Context) bool {
	var ready []*podLog
	for _, pl := range r.pods {
		if pl.state == "" && !pl.gone && (!r.p.Follow || pl.pod.Status.Phase != corev1.PodPending) {
			ready = append(ready, pl)
		}
	}
	sort.Slice(ready, func(i, j int) bool {
		a, b := ready[i].pod, ready[j].pod
		if !a.CreationTimestamp.Equal(&b.CreationTimestamp) {
			return a.CreationTimestamp.Before(&b.CreationTimestamp)
		}
		return a.Name < b.Name
	})
	n := 0
	for ; n < len(ready) && r.active < logParentMax; n++ {
		r.start(ctx, ready[n])
	}
	return n > 0
}

// start opens one stream for a pod with all its containers, prefixed with
// the container name when there are several.
func (r *parentLogs) start(ctx context.Context, pl *podLog) {
	pctx, cancel := context.WithCancel(ctx)
	pl.state, pl.cancel = "streaming", cancel
	r.started = append(r.started, pl)
	r.active++
	p := LogsSubscribeParams{Context: r.p.Context, Namespace: r.p.Namespace, Pod: pl.pod.Name,
		Previous: r.p.Previous, TailLines: r.p.TailLines, Follow: r.p.Follow, Timestamps: r.p.Timestamps}
	var names []string
	for _, c := range pl.pod.Spec.Containers {
		names = append(names, c.Name)
	}
	r.wg.Add(1)
	go func() {
		defer r.wg.Done()
		defer cancel()
		lines := make(chan string)
		wait := r.d.readAll(pctx, r.cs, p, names, len(names) > 1, lines)
		for l := range lines {
			select {
			case r.lines <- podLine{pl, l}:
			case <-pctx.Done(): // drop; the readers stop
			}
		}
		select {
		case r.done <- podDone{pl, wait()}:
		case <-ctx.Done():
		}
	}()
}

// watch opens a watch and forwards its events to run until ctx is done. When
// the watch closes, or fails to open (after watchRetry), it sends a closed
// event so run reopens it.
func (r *parentLogs) watch(ctx context.Context, pods bool, gen int, open func(context.Context) (watch.Interface, error)) {
	w, err := open(ctx)
	r.wg.Add(1)
	go func() {
		defer r.wg.Done()
		if err != nil {
			select {
			case <-time.After(watchRetry):
			case <-ctx.Done():
				return
			}
		} else {
			defer w.Stop()
		forward:
			for {
				select {
				case ev, ok := <-w.ResultChan():
					if !ok {
						break forward
					}
					select {
					case r.events <- watchEvent{pods: pods, gen: gen, ev: ev}:
					case <-ctx.Done():
						return
					}
				case <-ctx.Done():
					return
				}
			}
		}
		select {
		case r.events <- watchEvent{pods: pods, gen: gen, closed: true}:
		case <-ctx.Done():
		}
	}()
}
