package main

import (
	"encoding/json"
	"errors"
	"os"
	"strings"
)

// ServiceCfg là một systemd unit được theo dõi. Restartable=false: chỉ xem, không cho khởi động lại
// từ app (ví dụ docker, sshd, firewalld: khởi động lại từ xa có thể làm mất kết nối hoặc dừng mọi container).
type ServiceCfg struct {
	Name        string `json:"name"`
	Restartable bool   `json:"restartable"`
}

type Thresholds struct {
	CPU         float64 `json:"cpu"`           // % CPU trung bình 5 phút
	LoadPerCore float64 `json:"load_per_core"` // load5 / số core
	Mem         float64 `json:"mem"`           // % RAM đã dùng
	Swap        float64 `json:"swap"`          // % swap đã dùng
	DiskWarn    float64 `json:"disk_warn"`
	DiskCrit    float64 `json:"disk_crit"`
	CertDays    int     `json:"cert_days"` // cảnh báo khi chứng chỉ còn ít hơn N ngày
}

type TelegramCfg struct {
	BotToken string `json:"bot_token"`
	ChatID   string `json:"chat_id"`
}

type Config struct {
	ServerName       string       `json:"server_name"`
	Listen           string       `json:"listen"`
	Token            string       `json:"token"`
	TokenFile        string       `json:"token_file"`
	DataDir          string       `json:"data_dir"`
	DockerSocket     string       `json:"docker_socket"`
	CertDir          string       `json:"cert_dir"`
	JournalMaxSize   string       `json:"journal_max_size"`
	Services         []ServiceCfg `json:"services"`
	IgnoreContainers []string     `json:"ignore_containers"`
	IgnoreCerts      []string     `json:"ignore_certs"`
	Thresholds       Thresholds   `json:"thresholds"`
	Telegram         TelegramCfg  `json:"telegram"`
}

func defaultConfig() Config {
	host, _ := os.Hostname()
	return Config{
		ServerName:     host,
		Listen:         "127.0.0.1:18600",
		TokenFile:      "/etc/zenix-agent/token",
		DataDir:        "/var/lib/zenix-agent",
		DockerSocket:   "/var/run/docker.sock",
		CertDir:        "/etc/letsencrypt/live",
		JournalMaxSize: "500M",
		Services: []ServiceCfg{
			{"lshttpd", true},
			{"mariadb", true},
			{"valkey", true},
			{"fail2ban", true},
			{"crond", true},
			{"shopee-web", true},
			{"ai-server-admin", true},
			{"english-learner-admin", true},
			{"docker", false},
			{"sshd", false},
			{"firewalld", false},
		},
		Thresholds: Thresholds{
			CPU: 90, LoadPerCore: 1.5, Mem: 90, Swap: 80,
			DiskWarn: 85, DiskCrit: 95, CertDays: 14,
		},
	}
}

func loadConfig(path string) (Config, error) {
	cfg := defaultConfig()
	if path != "" {
		b, err := os.ReadFile(path)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return cfg, err
		}
		if err == nil {
			if err := json.Unmarshal(b, &cfg); err != nil {
				return cfg, err
			}
		}
	}
	if cfg.Token == "" && cfg.TokenFile != "" {
		b, err := os.ReadFile(cfg.TokenFile)
		if err != nil {
			return cfg, errors.New("không đọc được token: " + err.Error())
		}
		cfg.Token = strings.TrimSpace(string(b))
	}
	if len(cfg.Token) < 24 {
		return cfg, errors.New("token phải dài ít nhất 24 ký tự (tạo bằng: zenix-agent -gen-token)")
	}
	return cfg, nil
}

func (c *Config) service(name string) (ServiceCfg, bool) {
	for _, s := range c.Services {
		if s.Name == name {
			return s, true
		}
	}
	return ServiceCfg{}, false
}

func (c *Config) ignored(container string) bool {
	for _, n := range c.IgnoreContainers {
		if n == container {
			return true
		}
	}
	return false
}

func (c *Config) certIgnored(name string) bool {
	for _, n := range c.IgnoreCerts {
		if n == name {
			return true
		}
	}
	return false
}
