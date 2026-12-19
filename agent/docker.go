package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"
)

type Docker struct {
	c *http.Client

	mu    sync.RWMutex
	stats map[string]ctrStats // theo container ID
	at    time.Time
}

type ctrStats struct {
	CPU      float64
	MemUsage uint64
	MemLimit uint64
}

type Container struct {
	ID       string  `json:"id"`
	Name     string  `json:"name"`
	Image    string  `json:"image"`
	Project  string  `json:"project"`
	State    string  `json:"state"`  // running, exited, restarting, paused, dead, created
	Status   string  `json:"status"` // "Up 3 days (healthy)"
	Health   string  `json:"health"` // healthy, unhealthy, starting, ""
	Created  int64   `json:"created"`
	CPU      float64 `json:"cpu"`
	MemUsage uint64  `json:"mem_usage"`
	MemLimit uint64  `json:"mem_limit"`
	Ignored  bool    `json:"ignored"`
}

func newDocker(sock string) *Docker {
	tr := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "unix", sock)
		},
		MaxIdleConns: 16, MaxIdleConnsPerHost: 16,
	}
	return &Docker{c: &http.Client{Transport: tr}, stats: map[string]ctrStats{}}
}

func (d *Docker) do(ctx context.Context, method, path string, out any) error {
	req, err := http.NewRequestWithContext(ctx, method, "http://docker"+path, nil)
	if err != nil {
		return err
	}
	resp, err := d.c.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 && resp.StatusCode != http.StatusNotModified {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		var e struct{ Message string }
		if json.Unmarshal(b, &e) == nil && e.Message != "" {
			return fmt.Errorf("docker: %s", e.Message)
		}
		return fmt.Errorf("docker: HTTP %d", resp.StatusCode)
	}
	if out != nil {
		return json.NewDecoder(resp.Body).Decode(out)
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	return nil
}

type apiContainer struct {
	ID      string            `json:"Id"`
	Names   []string          `json:"Names"`
	Image   string            `json:"Image"`
	State   string            `json:"State"`
	Status  string            `json:"Status"`
	Created int64             `json:"Created"`
	Labels  map[string]string `json:"Labels"`
}

func healthOf(status string) string {
	switch {
	case strings.Contains(status, "(unhealthy)"):
		return "unhealthy"
	case strings.Contains(status, "(healthy)"):
		return "healthy"
	case strings.Contains(status, "health: starting"):
		return "starting"
	}
	return ""
}

func (d *Docker) List(ctx context.Context, cfg *Config) ([]Container, error) {
	var raw []apiContainer
	if err := d.do(ctx, "GET", "/containers/json?all=1", &raw); err != nil {
		return nil, err
	}
	d.mu.RLock()
	defer d.mu.RUnlock()
	out := make([]Container, 0, len(raw))
	for _, c := range raw {
		name := c.ID[:12]
		if len(c.Names) > 0 {
			name = strings.TrimPrefix(c.Names[0], "/")
		}
		ct := Container{
			ID: c.ID[:12], Name: name, Image: c.Image, Project: c.Labels["com.docker.compose.project"],
			State: c.State, Status: c.Status, Health: healthOf(c.Status), Created: c.Created,
			Ignored: cfg.ignored(name),
		}
		if s, ok := d.stats[ct.ID]; ok && c.State == "running" {
			ct.CPU, ct.MemUsage, ct.MemLimit = s.CPU, s.MemUsage, s.MemLimit
		}
		out = append(out, ct)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out, nil
}

type apiStats struct {
	CPUStats    cpuStat `json:"cpu_stats"`
	PreCPUStats cpuStat `json:"precpu_stats"`
	MemoryStats struct {
		Usage uint64            `json:"usage"`
		Limit uint64            `json:"limit"`
		Stats map[string]uint64 `json:"stats"`
	} `json:"memory_stats"`
}

type cpuStat struct {
	CPUUsage struct {
		TotalUsage uint64 `json:"total_usage"`
	} `json:"cpu_usage"`
	SystemUsage uint64 `json:"system_cpu_usage"`
	OnlineCPUs  int    `json:"online_cpus"`
}

func (d *Docker) oneStats(ctx context.Context, id string) (ctrStats, error) {
	var s apiStats
	if err := d.do(ctx, "GET", "/containers/"+id+"/stats?stream=false", &s); err != nil {
		return ctrStats{}, err
	}
	var cpu float64
	cd := float64(s.CPUStats.CPUUsage.TotalUsage) - float64(s.PreCPUStats.CPUUsage.TotalUsage)
	sd := float64(s.CPUStats.SystemUsage) - float64(s.PreCPUStats.SystemUsage)
	if cd > 0 && sd > 0 {
		n := s.CPUStats.OnlineCPUs
		if n == 0 {
			n = 1
		}
		cpu = cd / sd * float64(n) * 100
	}
	mem := s.MemoryStats.Usage
	if v, ok := s.MemoryStats.Stats["inactive_file"]; ok && v < mem { // giống `docker stats` (cgroup v2)
		mem -= v
	}
	return ctrStats{round1(cpu), mem, s.MemoryStats.Limit}, nil
}

// runStats làm mới CPU/RAM của các container đang chạy theo chu kỳ (mỗi lệnh stats mất ~1-2 giây).
func (d *Docker) runStats(cfg *Config) {
	for {
		d.refreshStats(cfg)
		time.Sleep(30 * time.Second)
	}
}

func (d *Docker) refreshStats(cfg *Config) {
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	list, err := d.List(ctx, cfg)
	if err != nil {
		return
	}
	res := map[string]ctrStats{}
	var mu sync.Mutex
	var wg sync.WaitGroup
	sem := make(chan struct{}, 8)
	for _, c := range list {
		if c.State != "running" {
			continue
		}
		wg.Add(1)
		go func(id string) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			if s, err := d.oneStats(ctx, id); err == nil {
				mu.Lock()
				res[id] = s
				mu.Unlock()
			}
		}(c.ID)
	}
	wg.Wait()
	d.mu.Lock()
	d.stats, d.at = res, time.Now()
	d.mu.Unlock()
}

func (d *Docker) Action(ctx context.Context, id, action string) error {
	switch action {
	case "start":
		return d.do(ctx, "POST", "/containers/"+url.PathEscape(id)+"/start", nil)
	case "stop", "restart":
		return d.do(ctx, "POST", "/containers/"+url.PathEscape(id)+"/"+action+"?t=15", nil)
	}
	return fmt.Errorf("thao tác không hợp lệ: %s", action)
}

// Logs đọc `tail` dòng cuối. Container không có TTY trả về luồng ghép kênh (header 8 byte mỗi khung).
func (d *Docker) Logs(ctx context.Context, id string, tail int) (string, error) {
	req, _ := http.NewRequestWithContext(ctx, "GET",
		fmt.Sprintf("http://docker/containers/%s/logs?stdout=1&stderr=1&timestamps=1&tail=%d", url.PathEscape(id), tail), nil)
	resp, err := d.c.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return "", err
	}
	if resp.StatusCode >= 300 {
		return "", fmt.Errorf("docker: HTTP %d", resp.StatusCode)
	}
	return demux(b), nil
}

func demux(b []byte) string {
	if len(b) < 8 || b[0] > 2 || b[1] != 0 || b[2] != 0 || b[3] != 0 {
		return string(b)
	}
	var out bytes.Buffer
	for len(b) >= 8 {
		n := int(binary.BigEndian.Uint32(b[4:8]))
		b = b[8:]
		if n > len(b) {
			n = len(b)
		}
		out.Write(b[:n])
		b = b[n:]
	}
	return out.String()
}

// Prune xoá image "dangling" và build cache. Không đụng tới volume hay container đã dừng.
func (d *Docker) Prune(ctx context.Context) (string, error) {
	var img struct {
		ImagesDeleted  []any  `json:"ImagesDeleted"`
		SpaceReclaimed uint64 `json:"SpaceReclaimed"`
	}
	filters := url.QueryEscape(`{"dangling":["true"]}`)
	if err := d.do(ctx, "POST", "/images/prune?filters="+filters, &img); err != nil {
		return "", err
	}
	var bc struct {
		SpaceReclaimed uint64 `json:"SpaceReclaimed"`
	}
	if err := d.do(ctx, "POST", "/build/prune", &bc); err != nil {
		return "", err
	}
	return fmt.Sprintf("Đã xoá %d image không dùng (%s) và build cache (%s). Tổng giải phóng: %s",
		len(img.ImagesDeleted), humanBytes(img.SpaceReclaimed), humanBytes(bc.SpaceReclaimed),
		humanBytes(img.SpaceReclaimed+bc.SpaceReclaimed)), nil
}

type DockerDF struct {
	Images          int    `json:"images"`
	ImagesSize      uint64 `json:"images_size"`
	ImagesDangling  int    `json:"images_dangling"`
	DanglingSize    uint64 `json:"dangling_size"`
	BuildCacheSize  uint64 `json:"build_cache_size"`
	BuildCacheItems int    `json:"build_cache_items"`
}

func (d *Docker) DF(ctx context.Context) (DockerDF, error) {
	var raw struct {
		Images []struct {
			Size     int64    `json:"Size"`
			RepoTags []string `json:"RepoTags"`
		} `json:"Images"`
		BuildCache []struct {
			Size  int64 `json:"Size"`
			InUse bool  `json:"InUse"`
		} `json:"BuildCache"`
	}
	var df DockerDF
	if err := d.do(ctx, "GET", "/system/df?type=image&type=build-cache", &raw); err != nil {
		return df, err
	}
	for _, im := range raw.Images {
		df.Images++
		df.ImagesSize += uint64(im.Size)
		if len(im.RepoTags) == 0 || (len(im.RepoTags) == 1 && im.RepoTags[0] == "<none>:<none>") {
			df.ImagesDangling++
			df.DanglingSize += uint64(im.Size)
		}
	}
	for _, bc := range raw.BuildCache {
		df.BuildCacheItems++
		df.BuildCacheSize += uint64(bc.Size)
	}
	return df, nil
}

func humanBytes(b uint64) string {
	const unit = 1024
	if b < unit {
		return fmt.Sprintf("%d B", b)
	}
	div, exp := uint64(unit), 0
	for n := b / unit; n >= unit; n /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f %ciB", float64(b)/float64(div), "KMGTPE"[exp])
}
