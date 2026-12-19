package main

import (
	"bufio"
	"os"
	"os/user"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const clkTck = 100 // USER_HZ trên Linux x86_64

// ---------- đọc /proc ----------

type cpuTimes struct{ total, idle uint64 }

func readCPU() cpuTimes {
	f, err := os.Open("/proc/stat")
	if err != nil {
		return cpuTimes{}
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	if !sc.Scan() {
		return cpuTimes{}
	}
	fields := strings.Fields(sc.Text())
	var t cpuTimes
	for i, s := range fields[1:] {
		v, _ := strconv.ParseUint(s, 10, 64)
		if i >= 8 { // guest, guest_nice đã nằm trong user/nice
			break
		}
		t.total += v
		if i == 3 || i == 4 { // idle, iowait
			t.idle += v
		}
	}
	return t
}

type memInfo struct {
	Total, Available, SwapTotal, SwapFree uint64
}

func readMem() memInfo {
	var m memInfo
	f, err := os.Open("/proc/meminfo")
	if err != nil {
		return m
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		parts := strings.Fields(sc.Text())
		if len(parts) < 2 {
			continue
		}
		v, _ := strconv.ParseUint(parts[1], 10, 64)
		v *= 1024
		switch parts[0] {
		case "MemTotal:":
			m.Total = v
		case "MemAvailable:":
			m.Available = v
		case "SwapTotal:":
			m.SwapTotal = v
		case "SwapFree:":
			m.SwapFree = v
		}
	}
	return m
}

func readLoad() [3]float64 {
	var l [3]float64
	b, err := os.ReadFile("/proc/loadavg")
	if err != nil {
		return l
	}
	f := strings.Fields(string(b))
	for i := 0; i < 3 && i < len(f); i++ {
		l[i], _ = strconv.ParseFloat(f[i], 64)
	}
	return l
}

func readUptime() float64 {
	b, err := os.ReadFile("/proc/uptime")
	if err != nil {
		return 0
	}
	v, _ := strconv.ParseFloat(strings.Fields(string(b))[0], 64)
	return v
}

var virtualIfPrefixes = []string{"lo", "docker", "veth", "br-", "virbr", "wg", "tun", "tap"}

// readNet cộng dồn byte nhận/gửi của các card mạng thật.
func readNet() (rx, tx uint64) {
	f, err := os.Open("/proc/net/dev")
	if err != nil {
		return
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := sc.Text()
		i := strings.IndexByte(line, ':')
		if i < 0 {
			continue
		}
		name := strings.TrimSpace(line[:i])
		virtual := false
		for _, p := range virtualIfPrefixes {
			if strings.HasPrefix(name, p) {
				virtual = true
				break
			}
		}
		if virtual {
			continue
		}
		f := strings.Fields(line[i+1:])
		if len(f) < 9 {
			continue
		}
		r, _ := strconv.ParseUint(f[0], 10, 64)
		t, _ := strconv.ParseUint(f[8], 10, 64)
		rx += r
		tx += t
	}
	return
}

type FS struct {
	Mount   string  `json:"mount"`
	Device  string  `json:"device"`
	FSType  string  `json:"fstype"`
	Total   uint64  `json:"total"`
	Used    uint64  `json:"used"`
	Free    uint64  `json:"free"`
	UsedPct float64 `json:"used_pct"`
}

var realFS = map[string]bool{"ext4": true, "ext3": true, "xfs": true, "btrfs": true, "vfat": true, "zfs": true}

func readDisks() []FS {
	f, err := os.Open("/proc/mounts")
	if err != nil {
		return nil
	}
	defer f.Close()
	seen := map[string]bool{}
	var out []FS
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		p := strings.Fields(sc.Text())
		if len(p) < 3 || !realFS[p[2]] || seen[p[0]] {
			continue
		}
		seen[p[0]] = true
		var st syscall.Statfs_t
		if syscall.Statfs(p[1], &st) != nil {
			continue
		}
		bs := uint64(st.Bsize)
		total := st.Blocks * bs
		free := st.Bavail * bs
		used := total - st.Bfree*bs
		if total == 0 {
			continue
		}
		// Giống df: phần trăm tính trên phần người dùng thường dùng được.
		pct := float64(used) / float64(used+free) * 100
		out = append(out, FS{p[1], p[0], p[2], total, used, free, round1(pct)})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Mount < out[j].Mount })
	return out
}

func osPretty() string {
	b, err := os.ReadFile("/etc/os-release")
	if err != nil {
		return runtime.GOOS
	}
	for _, l := range strings.Split(string(b), "\n") {
		if strings.HasPrefix(l, "PRETTY_NAME=") {
			return strings.Trim(l[len("PRETTY_NAME="):], `"`)
		}
	}
	return runtime.GOOS
}

func kernel() string {
	b, _ := os.ReadFile("/proc/sys/kernel/osrelease")
	return strings.TrimSpace(string(b))
}

// ---------- tiến trình ----------

type Process struct {
	PID     int     `json:"pid"`
	User    string  `json:"user"`
	Name    string  `json:"name"`
	Command string  `json:"command"`
	CPU     float64 `json:"cpu"` // % của một core, giống top
	RSS     uint64  `json:"rss"`
}

type procTick struct {
	ticks uint64
}

var uidCache sync.Map

func uidName(uid uint32) string {
	if v, ok := uidCache.Load(uid); ok {
		return v.(string)
	}
	name := strconv.Itoa(int(uid))
	if u, err := user.LookupId(name); err == nil {
		name = u.Username
	}
	uidCache.Store(uid, name)
	return name
}

func readProcs(prev map[int]procTick, elapsed float64) ([]Process, map[int]procTick) {
	next := make(map[int]procTick, len(prev))
	entries, _ := os.ReadDir("/proc")
	page := uint64(os.Getpagesize())
	var out []Process
	for _, e := range entries {
		pid, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		dir := filepath.Join("/proc", e.Name())
		b, err := os.ReadFile(dir + "/stat")
		if err != nil {
			continue
		}
		s := string(b)
		l, r := strings.IndexByte(s, '('), strings.LastIndexByte(s, ')')
		if l < 0 || r < l {
			continue
		}
		name := s[l+1 : r]
		f := strings.Fields(s[r+1:])
		if len(f) < 22 {
			continue
		}
		ut, _ := strconv.ParseUint(f[11], 10, 64)
		stt, _ := strconv.ParseUint(f[12], 10, 64)
		rss, _ := strconv.ParseUint(f[21], 10, 64)
		ticks := ut + stt
		next[pid] = procTick{ticks}
		cpu := 0.0
		if p, ok := prev[pid]; ok && elapsed > 0 && ticks >= p.ticks {
			cpu = float64(ticks-p.ticks) / clkTck / elapsed * 100
		}
		if rss == 0 { // luồng nhân, bỏ qua
			continue
		}
		var uid uint32
		var st syscall.Stat_t
		if syscall.Stat(dir, &st) == nil {
			uid = st.Uid
		}
		out = append(out, Process{PID: pid, Name: name, CPU: round1(cpu), RSS: rss * page, User: uidName(uid)})
	}
	return out, next
}

func cmdline(pid int) string {
	b, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/cmdline")
	if err != nil {
		return ""
	}
	s := strings.TrimSpace(strings.ReplaceAll(string(b), "\x00", " "))
	if len(s) > 200 {
		s = s[:200] + "…"
	}
	return s
}

// ---------- bộ lấy mẫu ----------

type Sample struct {
	T      int64   `json:"t"`
	CPU    float64 `json:"cpu"`
	Mem    float64 `json:"mem"`
	Swap   float64 `json:"swap"`
	Load1  float64 `json:"load1"`
	RxRate float64 `json:"rx"`
	TxRate float64 `json:"tx"`
}

type HostSnapshot struct {
	Hostname  string     `json:"hostname"`
	OS        string     `json:"os"`
	Kernel    string     `json:"kernel"`
	Cores     int        `json:"cores"`
	Uptime    float64    `json:"uptime"`
	CPU       float64    `json:"cpu"`
	Load      [3]float64 `json:"load"`
	MemTotal  uint64     `json:"mem_total"`
	MemUsed   uint64     `json:"mem_used"`
	MemPct    float64    `json:"mem_pct"`
	SwapTotal uint64     `json:"swap_total"`
	SwapUsed  uint64     `json:"swap_used"`
	SwapPct   float64    `json:"swap_pct"`
	MemAvail  uint64     `json:"mem_available"`
	Disks     []FS       `json:"disks"`
	RxRate    float64    `json:"rx_rate"`
	TxRate    float64    `json:"tx_rate"`
	Procs     int        `json:"procs"`
	Time      int64      `json:"time"`
}

const (
	sampleEvery = 10 * time.Second
	historyLen  = 24 * 60 * 60 / 10 // 24 giờ
)

type Host struct {
	mu      sync.RWMutex
	snap    HostSnapshot
	history []Sample
	procs   []Process

	lastCPU            cpuTimes
	lastRx, lastTx     uint64
	lastAt             time.Time
	procPrev           map[int]procTick
	hostname, os, kern string
}

func newHost() *Host {
	h := &Host{procPrev: map[int]procTick{}}
	h.hostname, _ = os.Hostname()
	h.os = osPretty()
	h.kern = kernel()
	h.sample()
	return h
}

func (h *Host) run() {
	t := time.NewTicker(sampleEvery)
	for range t.C {
		h.sample()
	}
}

func (h *Host) sample() {
	now := time.Now()
	cpu := readCPU()
	rx, tx := readNet()
	m := readMem()
	elapsed := now.Sub(h.lastAt).Seconds()

	var cpuPct, rxRate, txRate float64
	if !h.lastAt.IsZero() {
		if dt := cpu.total - h.lastCPU.total; dt > 0 {
			cpuPct = float64(dt-(cpu.idle-h.lastCPU.idle)) / float64(dt) * 100
		}
		if elapsed > 0 && rx >= h.lastRx && tx >= h.lastTx {
			rxRate = float64(rx-h.lastRx) / elapsed
			txRate = float64(tx-h.lastTx) / elapsed
		}
	}
	procs, next := readProcs(h.procPrev, elapsed)
	h.lastCPU, h.lastRx, h.lastTx, h.lastAt, h.procPrev = cpu, rx, tx, now, next

	memUsed := m.Total - m.Available
	swapUsed := m.SwapTotal - m.SwapFree
	s := HostSnapshot{
		Hostname: h.hostname, OS: h.os, Kernel: h.kern, Cores: runtime.NumCPU(),
		Uptime: readUptime(), CPU: round1(cpuPct), Load: readLoad(),
		MemTotal: m.Total, MemUsed: memUsed, MemPct: round1(pct(memUsed, m.Total)), MemAvail: m.Available,
		SwapTotal: m.SwapTotal, SwapUsed: swapUsed, SwapPct: round1(pct(swapUsed, m.SwapTotal)),
		Disks: readDisks(), RxRate: rxRate, TxRate: txRate, Procs: len(procs), Time: now.Unix(),
	}
	sort.Slice(procs, func(i, j int) bool { return procs[i].CPU > procs[j].CPU })

	h.mu.Lock()
	defer h.mu.Unlock()
	h.snap = s
	h.procs = procs
	h.history = append(h.history, Sample{now.Unix(), s.CPU, s.MemPct, s.SwapPct, s.Load[0], rxRate, txRate})
	if len(h.history) > historyLen {
		h.history = append([]Sample(nil), h.history[len(h.history)-historyLen:]...)
	}
}

func (h *Host) Snapshot() HostSnapshot {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.snap
}

// History trả về tối đa maxPoints điểm trong `minutes` phút gần nhất (lấy trung bình theo nhóm).
func (h *Host) History(minutes, maxPoints int) []Sample {
	h.mu.RLock()
	defer h.mu.RUnlock()
	cut := time.Now().Add(-time.Duration(minutes) * time.Minute).Unix()
	i := sort.Search(len(h.history), func(i int) bool { return h.history[i].T >= cut })
	src := h.history[i:]
	if len(src) <= maxPoints {
		return append([]Sample(nil), src...)
	}
	step := (len(src) + maxPoints - 1) / maxPoints
	out := make([]Sample, 0, maxPoints)
	for i := 0; i < len(src); i += step {
		end := min(i+step, len(src))
		var a Sample
		for _, s := range src[i:end] {
			a.CPU += s.CPU
			a.Mem += s.Mem
			a.Swap += s.Swap
			a.Load1 += s.Load1
			a.RxRate += s.RxRate
			a.TxRate += s.TxRate
		}
		n := float64(end - i)
		out = append(out, Sample{src[end-1].T, round1(a.CPU / n), round1(a.Mem / n), round1(a.Swap / n),
			round2(a.Load1 / n), a.RxRate / n, a.TxRate / n})
	}
	return out
}

// AvgCPU là CPU trung bình trong `d` gần nhất.
func (h *Host) AvgCPU(d time.Duration) float64 {
	h.mu.RLock()
	defer h.mu.RUnlock()
	cut := time.Now().Add(-d).Unix()
	var sum float64
	var n int
	for i := len(h.history) - 1; i >= 0 && h.history[i].T >= cut; i-- {
		sum += h.history[i].CPU
		n++
	}
	if n == 0 {
		return 0
	}
	return sum / float64(n)
}

func (h *Host) TopProcs(n int, by string) []Process {
	h.mu.RLock()
	ps := append([]Process(nil), h.procs...)
	h.mu.RUnlock()
	if by == "mem" {
		sort.Slice(ps, func(i, j int) bool { return ps[i].RSS > ps[j].RSS })
	}
	if len(ps) > n {
		ps = ps[:n]
	}
	for i := range ps {
		ps[i].Command = cmdline(ps[i].PID)
	}
	return ps
}

func pct(a, b uint64) float64 {
	if b == 0 {
		return 0
	}
	return float64(a) / float64(b) * 100
}

func round1(v float64) float64 { return float64(int64(v*10+0.5)) / 10 }
func round2(v float64) float64 { return float64(int64(v*100+0.5)) / 100 }
