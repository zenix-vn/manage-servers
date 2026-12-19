package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"
)

// Fix là cách xử lý gợi ý cho một cảnh báo; app hiển thị thành nút bấm.
type Fix struct {
	Kind   string `json:"kind"`   // system, container, service
	Target string `json:"target"` // id thao tác hệ thống / tên container / tên dịch vụ
	Action string `json:"action"` // run, restart, start
	Label  string `json:"label"`
}

type Alert struct {
	ID     string `json:"id"`
	Level  string `json:"level"` // warning, critical
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Fixes  []Fix  `json:"fixes,omitempty"`
}

func sysFix(id string) Fix {
	a, _ := findSysAction(id)
	return Fix{"system", id, "run", a.Label}
}

func evaluate(ctx context.Context, a *App) []Alert {
	cfg, th := a.cfg, a.cfg.Thresholds
	s := a.host.Snapshot()
	var out []Alert

	if avg := a.host.AvgCPU(5 * time.Minute); avg >= th.CPU {
		out = append(out, Alert{"cpu", "warning", "CPU cao kéo dài",
			fmt.Sprintf("CPU trung bình 5 phút là %.0f%%. Xem tab Công cụ → Tiến trình để tìm tiến trình gây tải.", avg), nil})
	}
	if s.Cores > 0 && s.Load[1]/float64(s.Cores) >= th.LoadPerCore {
		out = append(out, Alert{"load", "warning", "Tải hệ thống cao",
			fmt.Sprintf("Load 5 phút %.2f trên %d core.", s.Load[1], s.Cores), nil})
	}
	if s.MemPct >= th.Mem {
		lvl := "warning"
		if s.MemPct >= 97 {
			lvl = "critical"
		}
		out = append(out, Alert{"mem", lvl, "RAM sắp hết",
			fmt.Sprintf("Đã dùng %.0f%% RAM, còn trống %s. Xem các container/tiến trình dùng nhiều RAM nhất.", s.MemPct, humanBytes(s.MemAvail)),
			[]Fix{sysFix("drop_caches")}})
	}
	if s.SwapTotal > 0 && s.SwapPct >= th.Swap {
		al := Alert{ID: "swap", Level: "warning", Title: "Swap gần đầy",
			Detail: fmt.Sprintf("Swap đã dùng %.0f%% (%s / %s).", s.SwapPct, humanBytes(s.SwapUsed), humanBytes(s.SwapTotal))}
		if s.MemAvail > s.SwapUsed+2<<30 {
			al.Detail += fmt.Sprintf(" RAM còn trống %s, đủ để đưa dữ liệu swap về RAM.", humanBytes(s.MemAvail))
			al.Fixes = []Fix{sysFix("swap_reset")}
		} else {
			al.Detail += " RAM không đủ trống để làm trống swap; cần giảm tải bộ nhớ trước."
			al.Level = "critical"
		}
		out = append(out, al)
	}
	for _, d := range s.Disks {
		if d.UsedPct < th.DiskWarn {
			continue
		}
		lvl := "warning"
		if d.UsedPct >= th.DiskCrit {
			lvl = "critical"
		}
		out = append(out, Alert{"disk:" + d.Mount, lvl, "Ổ đĩa " + d.Mount + " sắp đầy",
			fmt.Sprintf("Đã dùng %.0f%%, còn %s.", d.UsedPct, humanBytes(d.Free)),
			[]Fix{sysFix("docker_prune"), sysFix("journal_vacuum")}})
	}

	if list, err := a.docker.List(ctx, cfg); err != nil {
		out = append(out, Alert{"docker", "critical", "Không kết nối được Docker", err.Error(), nil})
	} else {
		for _, c := range list {
			if c.Ignored {
				continue
			}
			switch {
			case c.State == "exited" && strings.HasPrefix(c.Status, "Exited (0)"):
				// Thoát bình thường (container chạy một lần như migrate): không cảnh báo.
			case c.State == "exited" || c.State == "dead":
				out = append(out, Alert{"ctr:" + c.Name, "critical", "Container " + c.Name + " đã dừng", c.Status,
					[]Fix{{"container", c.Name, "start", "Khởi động"}}})
			case c.State == "restarting":
				out = append(out, Alert{"ctr:" + c.Name, "critical", "Container " + c.Name + " khởi động lại liên tục",
					c.Status + ". Xem log để tìm nguyên nhân.", []Fix{{"container", c.Name, "restart", "Khởi động lại"}}})
			case c.Health == "unhealthy":
				out = append(out, Alert{"ctr:" + c.Name, "warning", "Container " + c.Name + " không khoẻ", c.Status,
					[]Fix{{"container", c.Name, "restart", "Khởi động lại"}}})
			}
		}
	}

	for _, sv := range listServices(ctx, cfg) {
		if !sv.Exists || sv.Active == "active" || sv.Active == "activating" || sv.Active == "reloading" {
			continue
		}
		al := Alert{ID: "svc:" + sv.Name, Level: "critical", Title: "Dịch vụ " + sv.Name + " không chạy",
			Detail: fmt.Sprintf("Trạng thái: %s (%s).", sv.Active, sv.Sub)}
		if sv.Restartable {
			al.Fixes = []Fix{{"service", sv.Name, "restart", "Khởi động lại"}}
		}
		out = append(out, al)
	}

	for _, c := range a.certs.Get(cfg.CertDir) {
		if c.DaysLeft >= th.CertDays || cfg.certIgnored(c.Name) {
			continue
		}
		lvl := "warning"
		detail := fmt.Sprintf("Còn %d ngày (%s).", c.DaysLeft, strings.Join(c.Domains, ", "))
		if c.DaysLeft < 3 {
			lvl = "critical"
		}
		if c.DaysLeft < 0 {
			detail = fmt.Sprintf("Đã hết hạn %d ngày (%s).", -c.DaysLeft, strings.Join(c.Domains, ", "))
		}
		out = append(out, Alert{"cert:" + c.Name, lvl, "Chứng chỉ " + c.Name + " sắp hết hạn", detail,
			[]Fix{sysFix("certbot_renew")}})
	}

	sort.SliceStable(out, func(i, j int) bool { return out[i].Level == "critical" && out[j].Level != "critical" })
	return out
}

// ---------- Telegram ----------

type Notifier struct {
	app    *App
	mu     sync.Mutex
	active map[string]Alert
	sentAt map[string]time.Time
	client *http.Client
}

func (n *Notifier) run() {
	n.active, n.sentAt = map[string]Alert{}, map[string]time.Time{}
	n.client = &http.Client{Timeout: 15 * time.Second}
	time.Sleep(90 * time.Second) // để có đủ lịch sử CPU trước lần đánh giá đầu
	for {
		n.tick()
		time.Sleep(time.Minute)
	}
}

func (n *Notifier) tick() {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	alerts := evaluate(ctx, n.app)
	now := time.Now()
	cur := map[string]Alert{}
	var msgs []string
	for _, al := range alerts {
		cur[al.ID] = al
		prev, existed := n.active[al.ID]
		escalated := existed && prev.Level != "critical" && al.Level == "critical"
		if (!existed || escalated) && now.Sub(n.sentAt[al.ID]) > 30*time.Minute {
			icon := "⚠️"
			if al.Level == "critical" {
				icon = "🔴"
			}
			msgs = append(msgs, fmt.Sprintf("%s %s\n%s", icon, al.Title, al.Detail))
			n.sentAt[al.ID] = now
		}
	}
	for id, al := range n.active {
		if _, ok := cur[id]; !ok {
			msgs = append(msgs, "✅ Đã ổn: "+al.Title)
		}
	}
	n.active = cur
	if len(msgs) > 0 {
		n.send(fmt.Sprintf("[%s]\n\n%s", n.app.cfg.ServerName, strings.Join(msgs, "\n\n")))
	}
}

func (n *Notifier) send(text string) {
	tg := n.app.cfg.Telegram
	body, _ := json.Marshal(map[string]any{"chat_id": tg.ChatID, "text": text, "disable_web_page_preview": true})
	resp, err := n.client.Post("https://api.telegram.org/bot"+tg.BotToken+"/sendMessage", "application/json", bytes.NewReader(body))
	if err == nil {
		resp.Body.Close()
	}
}
