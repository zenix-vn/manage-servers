package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// Job là một thao tác thay đổi trạng thái server. Mọi job được ghi vào audit log.
type Job struct {
	ID       string `json:"id"`
	Kind     string `json:"kind"`   // system, container, service
	Target   string `json:"target"` // tên container/dịch vụ/thao tác
	Action   string `json:"action"`
	Param    string `json:"param,omitempty"`
	Label    string `json:"label"`
	Status   string `json:"status"` // running, ok, error
	Output   string `json:"output"`
	Started  int64  `json:"started"`
	Finished int64  `json:"finished,omitempty"`
	By       string `json:"by"`
}

type Jobs struct {
	mu        sync.RWMutex
	list      []*Job // mới nhất cuối danh sách
	auditPath string
	busy      map[string]bool // chặn chạy trùng cùng một mục tiêu
}

func newJobs(dataDir string) *Jobs {
	_ = os.MkdirAll(dataDir, 0o700)
	j := &Jobs{auditPath: filepath.Join(dataDir, "audit.log"), busy: map[string]bool{}}
	j.loadTail(100)
	return j
}

func (j *Jobs) loadTail(n int) {
	b, err := os.ReadFile(j.auditPath)
	if err != nil {
		return
	}
	dec := json.NewDecoder(bytes.NewReader(b))
	for dec.More() {
		var job Job
		if dec.Decode(&job) != nil {
			break
		}
		j.list = append(j.list, &job)
	}
	if len(j.list) > n {
		j.list = j.list[len(j.list)-n:]
	}
}

func newID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

var errBusy = &apiError{409, "đang có thao tác khác chạy trên mục tiêu này"}

func (j *Jobs) Start(kind, target, action, param, label, by string, fn func(ctx context.Context) (string, error)) (*Job, error) {
	key := kind + "/" + target
	j.mu.Lock()
	if j.busy[key] {
		j.mu.Unlock()
		return nil, errBusy
	}
	j.busy[key] = true
	job := &Job{ID: newID(), Kind: kind, Target: target, Action: action, Param: param, Label: label,
		Status: "running", Started: time.Now().Unix(), By: by}
	j.list = append(j.list, job)
	if len(j.list) > 200 {
		j.list = j.list[len(j.list)-200:]
	}
	j.mu.Unlock()

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Minute)
		defer cancel()
		out, err := fn(ctx)
		if len(out) > 64<<10 {
			out = "…\n" + out[len(out)-64<<10:]
		}
		j.mu.Lock()
		job.Output = out
		job.Status = "ok"
		if err != nil {
			job.Status = "error"
			if job.Output != "" {
				job.Output += "\n"
			}
			job.Output += "Lỗi: " + err.Error()
		}
		job.Finished = time.Now().Unix()
		delete(j.busy, key)
		snapshot := *job
		j.mu.Unlock()
		j.audit(snapshot)
	}()
	return job, nil
}

func (j *Jobs) audit(job Job) {
	f, err := os.OpenFile(j.auditPath, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	_ = json.NewEncoder(f).Encode(job)
}

func (j *Jobs) Get(id string) (Job, bool) {
	j.mu.RLock()
	defer j.mu.RUnlock()
	for _, job := range j.list {
		if job.ID == id {
			return *job, true
		}
	}
	return Job{}, false
}

func (j *Jobs) Recent(n int) []Job {
	j.mu.RLock()
	defer j.mu.RUnlock()
	out := make([]Job, 0, n)
	for i := len(j.list) - 1; i >= 0 && len(out) < n; i-- {
		out = append(out, *j.list[i])
	}
	return out
}
