package engine

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"

	batchv1 "k8s.io/api/batch/v1"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	dynfake "k8s.io/client-go/dynamic/fake"
	"k8s.io/client-go/kubernetes"
	kfake "k8s.io/client-go/kubernetes/fake"
)

var (
	deployRef  = ResourceRef{Group: "apps", Version: "v1", Plural: "deployments"}
	cronjobRef = ResourceRef{Group: "batch", Version: "v1", Plural: "cronjobs"}
	baseTime   = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
)

// parentEnv serves the parent "web" (uid "parent-uid") in namespace ns from
// a fake dynamic client and objs from a fake clientset. Log streams come from
// open, by pod and container.
func parentEnv(t *testing.T, ref ResourceRef, spec map[string]any, open func(pod, container string) io.ReadCloser, objs ...runtime.Object) (*Detail, *kfake.Clientset) {
	t.Helper()
	oldI := logFlushInterval
	logFlushInterval = 5 * time.Millisecond
	t.Cleanup(func() { logFlushInterval = oldI })
	gvr := schema.GroupVersionResource{Group: ref.Group, Version: ref.Version, Resource: ref.Plural}
	o := &unstructured.Unstructured{Object: map[string]any{"apiVersion": "v1", "kind": "Parent",
		"metadata": map[string]any{"name": "web", "namespace": "ns", "uid": "parent-uid"}, "spec": spec}}
	dc := dynfake.NewSimpleDynamicClientWithCustomListKinds(runtime.NewScheme(), map[schema.GroupVersionResource]string{gvr: "ParentList"})
	if err := dc.Tracker().Create(gvr, o, "ns"); err != nil {
		t.Fatal(err)
	}
	cs := kfake.NewSimpleClientset(objs...)
	d := detailEnv(t, nil, cs, dc)
	d.Open = func(_ context.Context, _ kubernetes.Interface, p LogsSubscribeParams, c string) (io.ReadCloser, error) {
		return open(p.Pod, c), nil
	}
	return d, cs
}

// once is a stream with one line that then ends.
func once(pod, c string) io.ReadCloser {
	return io.NopCloser(strings.NewReader(pod + " " + c + "\n"))
}

// live is a stream with one line that stays open until closed.
func live(pod, c string) io.ReadCloser {
	r, w := io.Pipe()
	go fmt.Fprintln(w, pod+" "+c) // returns when read or when the reader is closed
	return r
}

func mkPod(name string, ls map[string]string, phase corev1.PodPhase, age int, containers ...string) *corev1.Pod {
	p := &corev1.Pod{ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "ns", Labels: ls,
		CreationTimestamp: metav1.NewTime(baseTime.Add(time.Duration(age) * time.Second))}}
	p.Status.Phase = phase
	for _, c := range containers {
		p.Spec.Containers = append(p.Spec.Containers, corev1.Container{Name: c})
	}
	return p
}

func startParent(t *testing.T, d *Detail, ctx context.Context, p LogsParentParams) (*emitted, <-chan struct{}) {
	t.Helper()
	raw, _ := json.Marshal(p)
	run, err := d.logsParent(ctx, raw)
	if err != nil {
		t.Fatal(err)
	}
	em := &emitted{}
	done := make(chan struct{})
	go func() { run(em.emit); close(done) }()
	return em, done
}

// parentEvents decodes what was emitted: lines by pod, every pods event and
// the event names.
func parentEvents(em *emitted) (lines map[string][]string, pods []Pods, evs []string) {
	evs, data := em.snapshot()
	lines = map[string][]string{}
	for i, e := range evs {
		switch e {
		case EventLines:
			var l Lines
			json.Unmarshal(data[i], &l)
			lines[l.Pod] = append(lines[l.Pod], l.Lines...)
		case EventPods:
			var p Pods
			json.Unmarshal(data[i], &p)
			pods = append(pods, p)
		}
	}
	return
}

// lastPods is the last pods event as "name:state" sorted, and its total.
func lastPods(em *emitted) (string, int) {
	_, pods, _ := parentEvents(em)
	if len(pods) == 0 {
		return "", -1
	}
	p := pods[len(pods)-1]
	var s []string
	for _, x := range p.Pods {
		s = append(s, x.Name+":"+x.State)
	}
	sort.Strings(s)
	return strings.Join(s, ","), p.Total
}

func waitPods(t *testing.T, em *emitted, want string, total int) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		got, n := lastPods(em)
		if got == want && n == total {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("pods = %q total %d, want %q total %d", got, n, want, total)
		}
		time.Sleep(time.Millisecond)
	}
}

func stop(t *testing.T, cancel context.CancelFunc, em *emitted, done <-chan struct{}) {
	t.Helper()
	cancel()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("subscription did not stop after cancel")
	}
	if _, _, evs := parentEvents(em); len(evs) > 0 && evs[len(evs)-1] == EventEnd {
		t.Error("end while following")
	}
}

var webSel = map[string]any{"selector": map[string]any{"matchLabels": map[string]any{"app": "web"}}}
var webLabels = map[string]string{"app": "web"}

func TestParentLogsDeployment(t *testing.T) {
	d, _ := parentEnv(t, deployRef, webSel, once,
		mkPod("web-a", webLabels, corev1.PodRunning, 0, "app"),
		mkPod("web-b", webLabels, corev1.PodRunning, 1, "app"),
		mkPod("web-c", webLabels, corev1.PodRunning, 2, "app"),
		mkPod("other", map[string]string{"app": "db"}, corev1.PodRunning, 0, "app"),
		mkPod("multi", map[string]string{"app": "web", "x": "y"}, corev1.PodRunning, 3, "a", "b"))
	em, done := startParent(t, d, context.Background(), LogsParentParams{Context: "c", Resource: deployRef, Namespace: "ns", Name: "web", TailLines: 100})
	<-done
	lines, pods, evs := parentEvents(em)
	want := map[string][]string{"web-a": {"web-a app"}, "web-b": {"web-b app"}, "web-c": {"web-c app"}}
	multi := lines["multi"]
	delete(lines, "multi")
	if !reflect.DeepEqual(lines, want) {
		t.Errorf("lines = %v", lines)
	}
	// A pod with several containers keeps the container prefix.
	sort.Strings(multi)
	if !reflect.DeepEqual(multi, []string{"[a] multi a", "[b] multi b"}) {
		t.Errorf("multi = %v", multi)
	}
	if first := pods[0]; first.Total != 4 || len(first.Pods) != 4 || first.Pods[0].Name != "web-a" || first.Pods[0].State != "streaming" {
		t.Errorf("first pods = %+v", first)
	}
	if got, total := lastPods(em); got != "multi:ended,web-a:ended,web-b:ended,web-c:ended" || total != 4 {
		t.Errorf("last pods = %s %d", got, total)
	}
	if evs[len(evs)-1] != EventEnd {
		t.Errorf("last event %s", evs[len(evs)-1])
	}
	// logs.subscribe lines carry no pod.
	if b, _ := json.Marshal(Lines{Lines: []string{"x"}}); string(b) != `{"lines":["x"]}` {
		t.Errorf("lines = %s", b)
	}
}

func TestParentLogsFollowNewAndDeletedPods(t *testing.T) {
	d, cs := parentEnv(t, deployRef, webSel, live, mkPod("web-a", webLabels, corev1.PodRunning, 0, "app"))
	ctx, cancel := context.WithCancel(context.Background())
	em, done := startParent(t, d, ctx, LogsParentParams{Context: "c", Resource: deployRef, Namespace: "ns", Name: "web", TailLines: 100, Follow: true})
	waitPods(t, em, "web-a:streaming", 1)

	pods := cs.CoreV1().Pods("ns")
	b := mkPod("web-b", webLabels, corev1.PodPending, 1, "app")
	if _, err := pods.Create(ctx, b, metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	waitPods(t, em, "web-a:streaming", 2) // pending: counted, not streamed
	// A pod of another parent is ignored even if the watch delivers it.
	if _, err := pods.Create(ctx, mkPod("db", map[string]string{"app": "db"}, corev1.PodRunning, 0, "app"), metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	b.Status.Phase = corev1.PodRunning
	if _, err := pods.Update(ctx, b, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	waitPods(t, em, "web-a:streaming,web-b:streaming", 2)
	waitFor(t, func() bool { l, _, _ := parentEvents(em); return len(l["web-b"]) == 1 && len(l["web-a"]) == 1 })

	if err := pods.Delete(ctx, "web-a", metav1.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	waitPods(t, em, "web-a:ended,web-b:streaming", 1)
	stop(t, cancel, em, done)
}

func job(name, uid, owner, key string, age int) *batchv1.Job {
	return &batchv1.Job{
		ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "ns", UID: types.UID(uid),
			CreationTimestamp: metav1.NewTime(baseTime.Add(time.Duration(age) * time.Second)),
			OwnerReferences:   []metav1.OwnerReference{{Kind: "CronJob", Name: "web", UID: types.UID(owner)}}},
		Spec: batchv1.JobSpec{Selector: &metav1.LabelSelector{MatchLabels: map[string]string{key: uid}}},
	}
}

func TestParentLogsCronJob(t *testing.T) {
	const key = "controller-uid" // the pre-1.27 key: read from the jobs, not hard-coded
	d, cs := parentEnv(t, cronjobRef, map[string]any{}, live,
		job("web-1", "u1", "parent-uid", key, 0),
		job("web-2", "u2", "parent-uid", key, 1),
		job("x-1", "ux", "other-uid", key, 0),
		mkPod("web-1-a", map[string]string{key: "u1"}, corev1.PodSucceeded, 0, "app"),
		mkPod("web-2-a", map[string]string{key: "u2"}, corev1.PodRunning, 1, "app"),
		mkPod("x-1-a", map[string]string{key: "ux"}, corev1.PodRunning, 0, "app"))
	ctx, cancel := context.WithCancel(context.Background())
	em, done := startParent(t, d, ctx, LogsParentParams{Context: "c", Resource: cronjobRef, Namespace: "ns", Name: "web", TailLines: 100, Follow: true})
	waitPods(t, em, "web-1-a:streaming,web-2-a:streaming", 2)

	// A third run appears while following; its pod joins.
	if _, err := cs.BatchV1().Jobs("ns").Create(ctx, job("web-3", "u3", "parent-uid", key, 2), metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	if _, err := cs.CoreV1().Pods("ns").Create(ctx, mkPod("web-3-a", map[string]string{key: "u3"}, corev1.PodRunning, 2, "app"), metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	waitPods(t, em, "web-1-a:streaming,web-2-a:streaming,web-3-a:streaming", 3)
	waitFor(t, func() bool { l, _, _ := parentEvents(em); return len(l["web-3-a"]) == 1 })
	stop(t, cancel, em, done)
}

func TestParentLogsCronJobWithoutJobs(t *testing.T) {
	d, _ := parentEnv(t, cronjobRef, map[string]any{}, live)
	ctx, cancel := context.WithCancel(context.Background())
	em, done := startParent(t, d, ctx, LogsParentParams{Context: "c", Resource: cronjobRef, Namespace: "ns", Name: "web", Follow: true})
	waitPods(t, em, "", 0)
	time.Sleep(30 * time.Millisecond) // following: no end while waiting for a run
	stop(t, cancel, em, done)

	// Without follow it ends after the empty pods event.
	em, done = startParent(t, d, context.Background(), LogsParentParams{Context: "c", Resource: cronjobRef, Namespace: "ns", Name: "web"})
	<-done
	_, pods, evs := parentEvents(em)
	if !reflect.DeepEqual(evs, []string{EventPods, EventEnd}) || len(pods[0].Pods) != 0 {
		t.Errorf("events = %v %+v", evs, pods)
	}
	if _, data := em.snapshot(); string(data[0]) != `{"pods":[],"total":0}` {
		t.Errorf("pods = %s", data[0])
	}
}

func TestParentLogsCap(t *testing.T) {
	old := logParentMax
	logParentMax = 2
	defer func() { logParentMax = old }()
	d, _ := parentEnv(t, deployRef, webSel, once,
		mkPod("web-new", webLabels, corev1.PodRunning, 2, "app"),
		mkPod("web-old", webLabels, corev1.PodRunning, 0, "app"),
		mkPod("web-mid", webLabels, corev1.PodRunning, 1, "app"))
	em, done := startParent(t, d, context.Background(), LogsParentParams{Context: "c", Resource: deployRef, Namespace: "ns", Name: "web"})
	<-done
	_, pods, _ := parentEvents(em)
	// Oldest first; the total counts the pod waiting for a slot.
	if want := (Pods{Pods: []PodLog{{"web-old", "streaming", ""}, {"web-mid", "streaming", ""}}, Total: 3}); !reflect.DeepEqual(pods[0], want) {
		t.Errorf("first pods = %+v", pods[0])
	}
	for _, p := range pods {
		streaming := 0
		for _, x := range p.Pods {
			if x.State == "streaming" {
				streaming++
			}
		}
		if streaming > 2 {
			t.Errorf("over the cap: %+v", p)
		}
	}
	// The slot freed by an ended stream goes to the third pod.
	if got, total := lastPods(em); got != "web-mid:ended,web-new:ended,web-old:ended" || total != 3 {
		t.Errorf("last pods = %s %d", got, total)
	}
}

func TestParentLogsRefused(t *testing.T) {
	cases := []struct {
		ref  ResourceRef
		spec map[string]any
		want string
	}{
		{ResourceRef{Version: "v1", Plural: "nodes"}, map[string]any{}, "has no pod logs"},
		{ResourceRef{Version: "v1", Plural: "pods"}, map[string]any{}, "has no pod logs"},
		{deployRef, map[string]any{"selector": map[string]any{}}, "selects no pods"},
		{ResourceRef{Version: "v1", Plural: "services"}, map[string]any{"type": "ExternalName"}, "selects no pods"},
	}
	for _, c := range cases {
		d, _ := parentEnv(t, c.ref, c.spec, once)
		raw, _ := json.Marshal(LogsParentParams{Context: "c", Resource: c.ref, Namespace: "ns", Name: "web"})
		_, err := d.logsParent(context.Background(), raw)
		if e, ok := err.(*Error); !ok || e.Code != CodeInvalidParams || !strings.Contains(e.Message, c.want) {
			t.Errorf("%s: %v", c.ref.Plural, err)
		}
	}
}
