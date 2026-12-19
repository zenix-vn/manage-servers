package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

type App struct {
	cfg    *Config
	host   *Host
	docker *Docker
	certs  *Certs
	jobs   *Jobs
	guard  *guard
}

type apiError struct {
	code int
	msg  string
}

func (e *apiError) Error() string { return e.msg }

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, err error) {
	code := http.StatusInternalServerError
	var ae *apiError
	if errors.As(err, &ae) {
		code = ae.code
	}
	writeJSON(w, code, map[string]string{"error": err.Error()})
}

func intQuery(r *http.Request, key string, def, lo, hi int) int {
	v, err := strconv.Atoi(r.URL.Query().Get(key))
	if err != nil {
		return def
	}
	return max(lo, min(hi, v))
}

// ---------- xác thực ----------

// guard khoá IP sau nhiều lần sai token.
type guard struct {
	mu   sync.Mutex
	fail map[string][]time.Time
}

func (g *guard) blocked(ip string) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	cut := time.Now().Add(-15 * time.Minute)
	ts := g.fail[ip][:0]
	for _, t := range g.fail[ip] {
		if t.After(cut) {
			ts = append(ts, t)
		}
	}
	g.fail[ip] = ts
	return len(ts) >= 10
}

func (g *guard) record(ip string) {
	g.mu.Lock()
	g.fail[ip] = append(g.fail[ip], time.Now())
	g.mu.Unlock()
}

func clientIP(r *http.Request) string {
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	if ip := net.ParseIP(host); ip != nil && ip.IsLoopback() {
		// Đứng sau LiteSpeed trên cùng máy: tin X-Forwarded-For (phần tử cuối do proxy thêm vào).
		if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
			parts := strings.Split(xff, ",")
			return strings.TrimSpace(parts[len(parts)-1])
		}
	}
	return host
}

func (a *App) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ip := clientIP(r)
		if a.guard.blocked(ip) {
			writeErr(w, &apiError{429, "quá nhiều lần sai token, thử lại sau 15 phút"})
			return
		}
		tok, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok || subtle.ConstantTimeCompare([]byte(tok), []byte(a.cfg.Token)) != 1 {
			a.guard.record(ip)
			time.Sleep(500 * time.Millisecond)
			writeErr(w, &apiError{401, "token không đúng"})
			return
		}
		next(w, r)
	}
}

// ---------- định tuyến ----------

func (a *App) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]any{"ok": true, "version": version})
	})
	h := func(pattern string, fn http.HandlerFunc) { mux.HandleFunc(pattern, a.auth(fn)) }

	h("GET /api/overview", a.overview)
	h("GET /api/history", a.history)
	h("GET /api/containers", a.containers)
	h("GET /api/containers/{name}/logs", a.containerLogs)
	h("POST /api/containers/{name}/{action}", a.containerAction)
	h("GET /api/services", a.services)
	h("GET /api/services/{name}/logs", a.serviceLogs)
	h("POST /api/services/{name}/restart", a.serviceRestart)
	h("GET /api/processes", a.processes)
	h("GET /api/certs", a.certsList)
	h("GET /api/security", a.security)
	h("GET /api/docker/df", a.dockerDF)
	h("GET /api/actions", func(w http.ResponseWriter, r *http.Request) { writeJSON(w, 200, sysActions) })
	h("POST /api/actions/{id}", a.sysAction)
	h("GET /api/jobs", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, a.jobs.Recent(intQuery(r, "limit", 50, 1, 200)))
	})
	h("GET /api/jobs/{id}", func(w http.ResponseWriter, r *http.Request) {
		job, ok := a.jobs.Get(r.PathValue("id"))
		if !ok {
			writeErr(w, &apiError{404, "không tìm thấy job"})
			return
		}
		writeJSON(w, 200, job)
	})
	return mux
}

func (a *App) overview(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	snap := a.host.Snapshot()
	alerts := evaluate(ctx, a)
	counts := map[string]int{}
	if list, err := a.docker.List(ctx, a.cfg); err == nil {
		for _, c := range list {
			counts["total"]++
			if c.State == "running" {
				counts["running"]++
			} else {
				counts["stopped"]++
			}
			if c.Health == "unhealthy" {
				counts["unhealthy"]++
			}
		}
	}
	writeJSON(w, 200, map[string]any{
		"server_name": a.cfg.ServerName, "host": snap, "alerts": alerts, "containers": counts,
		"history": a.host.History(60, 120),
	})
}

func (a *App) history(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, a.host.History(intQuery(r, "minutes", 60, 5, 1440), intQuery(r, "points", 120, 10, 500)))
}

func (a *App) containers(w http.ResponseWriter, r *http.Request) {
	list, err := a.docker.List(r.Context(), a.cfg)
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 200, list)
}

// findContainer chỉ nhận container đang có thật, tránh đưa chuỗi tuỳ ý vào đường dẫn API Docker.
func (a *App) findContainer(ctx context.Context, name string) (Container, error) {
	list, err := a.docker.List(ctx, a.cfg)
	if err != nil {
		return Container{}, err
	}
	for _, c := range list {
		if c.Name == name || c.ID == name {
			return c, nil
		}
	}
	return Container{}, &apiError{404, "không tìm thấy container " + name}
}

func (a *App) containerLogs(w http.ResponseWriter, r *http.Request) {
	c, err := a.findContainer(r.Context(), r.PathValue("name"))
	if err != nil {
		writeErr(w, err)
		return
	}
	logs, err := a.docker.Logs(r.Context(), c.ID, intQuery(r, "tail", 200, 10, 5000))
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]string{"logs": logs})
}

var actionLabels = map[string]string{"start": "Khởi động", "stop": "Dừng", "restart": "Khởi động lại"}

func (a *App) containerAction(w http.ResponseWriter, r *http.Request) {
	action := r.PathValue("action")
	label, ok := actionLabels[action]
	if !ok {
		writeErr(w, &apiError{400, "thao tác không hợp lệ"})
		return
	}
	c, err := a.findContainer(r.Context(), r.PathValue("name"))
	if err != nil {
		writeErr(w, err)
		return
	}
	job, err := a.jobs.Start("container", c.Name, action, "", label+" container "+c.Name, clientIP(r),
		func(ctx context.Context) (string, error) {
			if err := a.docker.Action(ctx, c.ID, action); err != nil {
				return "", err
			}
			time.Sleep(3 * time.Second)
			if now, err := a.findContainer(ctx, c.Name); err == nil {
				return "Trạng thái hiện tại: " + now.Status, nil
			}
			return "Xong", nil
		})
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 202, job)
}

func (a *App) services(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, listServices(r.Context(), a.cfg))
}

func (a *App) serviceLogs(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	if _, ok := a.cfg.service(name); !ok {
		writeErr(w, &apiError{404, "dịch vụ không nằm trong danh sách theo dõi"})
		return
	}
	logs, err := serviceLogs(r.Context(), name, intQuery(r, "lines", 200, 10, 5000))
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]string{"logs": logs})
}

func (a *App) serviceRestart(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	sc, ok := a.cfg.service(name)
	if !ok {
		writeErr(w, &apiError{404, "dịch vụ không nằm trong danh sách theo dõi"})
		return
	}
	if !sc.Restartable {
		writeErr(w, &apiError{403, "dịch vụ " + name + " chỉ được xem, không được khởi động lại từ xa"})
		return
	}
	job, err := a.jobs.Start("service", name, "restart", "", "Khởi động lại dịch vụ "+name, clientIP(r),
		func(ctx context.Context) (string, error) {
			if out, err := run(ctx, "systemctl", "restart", name+".service"); err != nil {
				return out, err
			}
			return run(ctx, "systemctl", "status", "--no-pager", "-n", "5", name+".service")
		})
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 202, job)
}

func (a *App) processes(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, a.host.TopProcs(intQuery(r, "limit", 20, 5, 100), r.URL.Query().Get("sort")))
}

func (a *App) certsList(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, a.certs.Get(a.cfg.CertDir))
}

func (a *App) security(w http.ResponseWriter, r *http.Request) {
	jails, err := fail2banStatus(r.Context())
	resp := map[string]any{"jails": jails}
	if err != nil {
		resp["error"] = err.Error()
	}
	writeJSON(w, 200, resp)
}

func (a *App) dockerDF(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
	defer cancel()
	df, err := a.docker.DF(ctx)
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 200, df)
}

func (a *App) sysAction(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	act, ok := findSysAction(id)
	if !ok {
		writeErr(w, &apiError{404, "không có thao tác " + id})
		return
	}
	var body struct {
		Param string `json:"param"`
	}
	_ = json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&body)
	if act.Param != "" && strings.TrimSpace(body.Param) == "" {
		writeErr(w, &apiError{400, "thiếu tham số " + act.Param})
		return
	}
	label := act.Label
	if body.Param != "" {
		label += " " + body.Param
	}
	job, err := a.jobs.Start("system", id, "run", body.Param, label, clientIP(r),
		func(ctx context.Context) (string, error) { return runSysAction(ctx, a, id, body.Param) })
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 202, job)
}
