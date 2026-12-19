package main

import (
	"context"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

func run(ctx context.Context, name string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = append(os.Environ(), "LANG=C", "SYSTEMD_COLORS=0")
	out, err := cmd.CombinedOutput()
	s := string(out)
	if err != nil {
		if strings.TrimSpace(s) == "" {
			return s, err
		}
		return s, fmt.Errorf("%v: %s", err, strings.TrimSpace(lastLines(s, 5)))
	}
	return s, nil
}

func lastLines(s string, n int) string {
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

// ---------- systemd ----------

type Service struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Active      string `json:"active"` // active, inactive, failed, activating…
	Sub         string `json:"sub"`
	MainPID     int    `json:"main_pid"`
	Memory      uint64 `json:"memory"`
	Since       string `json:"since"`
	Restartable bool   `json:"restartable"`
	Exists      bool   `json:"exists"`
}

func listServices(ctx context.Context, cfg *Config) []Service {
	if len(cfg.Services) == 0 {
		return nil
	}
	args := []string{"show", "--no-pager", "-p", "Id,Description,ActiveState,SubState,MainPID,MemoryCurrent,ActiveEnterTimestamp,LoadState"}
	for _, s := range cfg.Services {
		args = append(args, s.Name+".service")
	}
	out, _ := run(ctx, "systemctl", args...)
	blocks := strings.Split(strings.TrimSpace(out), "\n\n")
	res := make([]Service, 0, len(cfg.Services))
	for i, sc := range cfg.Services {
		s := Service{Name: sc.Name, Restartable: sc.Restartable}
		if i < len(blocks) {
			for _, l := range strings.Split(blocks[i], "\n") {
				k, v, _ := strings.Cut(l, "=")
				switch k {
				case "Description":
					s.Description = v
				case "ActiveState":
					s.Active = v
				case "SubState":
					s.Sub = v
				case "MainPID":
					s.MainPID, _ = strconv.Atoi(v)
				case "MemoryCurrent":
					s.Memory, _ = strconv.ParseUint(v, 10, 64) // "[not set]" -> 0
				case "ActiveEnterTimestamp":
					s.Since = v
				case "LoadState":
					s.Exists = v == "loaded"
				}
			}
		}
		res = append(res, s)
	}
	return res
}

func serviceLogs(ctx context.Context, name string, lines int) (string, error) {
	return run(ctx, "journalctl", "-u", name+".service", "-n", strconv.Itoa(lines), "--no-pager", "-o", "short-iso")
}

// ---------- chứng chỉ ----------

type Cert struct {
	Name     string   `json:"name"`
	Domains  []string `json:"domains"`
	NotAfter int64    `json:"not_after"`
	DaysLeft int      `json:"days_left"`
	Issuer   string   `json:"issuer"`
}

type Certs struct {
	mu   sync.RWMutex
	list []Cert
	at   time.Time
}

func (c *Certs) Get(dir string) []Cert {
	c.mu.RLock()
	fresh := time.Since(c.at) < time.Hour
	list := c.list
	c.mu.RUnlock()
	if fresh {
		return list
	}
	list = readCerts(dir)
	c.mu.Lock()
	c.list, c.at = list, time.Now()
	c.mu.Unlock()
	return list
}

func (c *Certs) Invalidate() {
	c.mu.Lock()
	c.at = time.Time{}
	c.mu.Unlock()
}

func readCerts(dir string) []Cert {
	paths, _ := filepath.Glob(filepath.Join(dir, "*", "cert.pem"))
	var out []Cert
	for _, p := range paths {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		blk, _ := pem.Decode(b)
		if blk == nil {
			continue
		}
		x, err := x509.ParseCertificate(blk.Bytes)
		if err != nil {
			continue
		}
		out = append(out, Cert{
			Name: filepath.Base(filepath.Dir(p)), Domains: x.DNSNames,
			NotAfter: x.NotAfter.Unix(), DaysLeft: int(time.Until(x.NotAfter).Hours() / 24),
			Issuer: x.Issuer.CommonName,
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].DaysLeft < out[j].DaysLeft })
	return out
}

// ---------- fail2ban ----------

type Jail struct {
	Name        string   `json:"name"`
	Banned      int      `json:"banned"`
	TotalBanned int      `json:"total_banned"`
	TotalFailed int      `json:"total_failed"`
	BannedIPs   []string `json:"banned_ips"`
}

var reKV = regexp.MustCompile(`(?m)^[\s|` + "`" + `-]*([A-Za-z ]+):\s*(.*)$`)

func fail2banStatus(ctx context.Context) ([]Jail, error) {
	out, err := run(ctx, "fail2ban-client", "status")
	if err != nil {
		return nil, err
	}
	var names []string
	for _, m := range reKV.FindAllStringSubmatch(out, -1) {
		if strings.TrimSpace(m[1]) == "Jail list" {
			for _, n := range strings.Split(m[2], ",") {
				if n = strings.TrimSpace(n); n != "" {
					names = append(names, n)
				}
			}
		}
	}
	var jails []Jail
	for _, n := range names {
		o, err := run(ctx, "fail2ban-client", "status", n)
		if err != nil {
			continue
		}
		j := Jail{Name: n}
		for _, m := range reKV.FindAllStringSubmatch(o, -1) {
			v := strings.TrimSpace(m[2])
			switch strings.TrimSpace(m[1]) {
			case "Currently banned":
				j.Banned, _ = strconv.Atoi(v)
			case "Total banned":
				j.TotalBanned, _ = strconv.Atoi(v)
			case "Total failed":
				j.TotalFailed, _ = strconv.Atoi(v)
			case "Banned IP list":
				j.BannedIPs = strings.Fields(v)
			}
		}
		jails = append(jails, j)
	}
	return jails, nil
}

// ---------- các thao tác hệ thống ----------

type SysAction struct {
	ID          string `json:"id"`
	Label       string `json:"label"`
	Description string `json:"description"`
	Danger      bool   `json:"danger"`
	Param       string `json:"param,omitempty"` // tên tham số bắt buộc, nếu có
}

var sysActions = []SysAction{
	{"drop_caches", "Giải phóng page cache", "Ghi đĩa (sync) rồi xoá cache của nhân. An toàn; ứng dụng có thể chậm vài giây khi nạp lại cache.", false, ""},
	{"swap_reset", "Làm trống swap", "Đưa dữ liệu trong swap về RAM (swapoff/swapon). Chỉ chạy khi RAM trống đủ chứa, có thể mất vài phút.", false, ""},
	{"docker_prune", "Dọn Docker", "Xoá image không gắn tag (dangling) và build cache. Không đụng tới volume, container hay image đang dùng.", false, ""},
	{"journal_vacuum", "Thu gọn nhật ký hệ thống", "Giữ journald trong giới hạn dung lượng cấu hình (mặc định 500M).", false, ""},
	{"certbot_renew", "Gia hạn chứng chỉ SSL", "Chạy certbot renew. Chứng chỉ chỉ được gia hạn khi còn dưới 30 ngày. Sau khi gia hạn, khởi động lại lshttpd để nạp chứng chỉ mới.", false, ""},
	{"fail2ban_unban", "Bỏ chặn IP", "Gỡ một IP khỏi mọi jail của fail2ban.", false, "ip"},
	{"kill_process", "Dừng tiến trình", "Gửi SIGTERM tới một tiến trình theo PID.", true, "pid"},
}

func findSysAction(id string) (SysAction, bool) {
	for _, a := range sysActions {
		if a.ID == id {
			return a, true
		}
	}
	return SysAction{}, false
}

func memLine() string {
	m := readMem()
	return fmt.Sprintf("RAM trống: %s · Swap đã dùng: %s", humanBytes(m.Available), humanBytes(m.SwapTotal-m.SwapFree))
}

func runSysAction(ctx context.Context, a *App, id, param string) (string, error) {
	switch id {
	case "drop_caches":
		before := memLine()
		syscall.Sync()
		if err := os.WriteFile("/proc/sys/vm/drop_caches", []byte("3"), 0); err != nil {
			return "", err
		}
		return "Trước: " + before + "\nSau:   " + memLine(), nil

	case "swap_reset":
		m := readMem()
		used := m.SwapTotal - m.SwapFree
		if used == 0 {
			return "Swap đang trống, không cần làm gì.", nil
		}
		const margin = 2 << 30
		if m.Available < used+margin {
			return "", fmt.Errorf("RAM trống (%s) không đủ để chứa %s từ swap cộng 2 GiB dự phòng; hãy giải phóng RAM trước",
				humanBytes(m.Available), humanBytes(used))
		}
		before := memLine()
		if out, err := run(ctx, "swapoff", "-a"); err != nil {
			_, _ = run(context.Background(), "swapon", "-a")
			return out, err
		}
		if out, err := run(ctx, "swapon", "-a"); err != nil {
			return out, err
		}
		return "Trước: " + before + "\nSau:   " + memLine(), nil

	case "docker_prune":
		return a.docker.Prune(ctx)

	case "journal_vacuum":
		return run(ctx, "journalctl", "--vacuum-size="+a.cfg.JournalMaxSize)

	case "certbot_renew":
		out, err := run(ctx, "certbot", "renew", "--no-random-sleep-on-renew")
		a.certs.Invalidate()
		return out, err

	case "fail2ban_unban":
		ip := net.ParseIP(strings.TrimSpace(param))
		if ip == nil {
			return "", errors.New("IP không hợp lệ")
		}
		return run(ctx, "fail2ban-client", "unban", ip.String())

	case "kill_process":
		pid, err := strconv.Atoi(strings.TrimSpace(param))
		if err != nil || pid <= 1 {
			return "", errors.New("PID không hợp lệ")
		}
		if pid == os.Getpid() {
			return "", errors.New("không thể dừng chính agent")
		}
		name := ""
		if b, err := os.ReadFile(fmt.Sprintf("/proc/%d/comm", pid)); err == nil {
			name = strings.TrimSpace(string(b))
		} else {
			return "", errors.New("không tìm thấy tiến trình")
		}
		for _, p := range []string{"systemd", "sshd", "dockerd", "containerd", "journald"} {
			if strings.HasPrefix(name, p) {
				return "", fmt.Errorf("tiến trình hệ thống %q được bảo vệ", name)
			}
		}
		if err := syscall.Kill(pid, syscall.SIGTERM); err != nil {
			return "", err
		}
		return fmt.Sprintf("Đã gửi SIGTERM tới %d (%s)", pid, name), nil
	}
	return "", fmt.Errorf("không có thao tác %q", id)
}
