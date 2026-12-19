// zenix-agent: agent giám sát và xử lý sự cố đơn giản cho server Linux, phục vụ app mobile Zenix Ops.
package main

import (
	"crypto/rand"
	"encoding/base64"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"time"
)

var version = "0.1.0"

func main() {
	cfgPath := flag.String("config", "/etc/zenix-agent/config.json", "đường dẫn file cấu hình")
	genToken := flag.Bool("gen-token", false, "in ra một token ngẫu nhiên rồi thoát")
	showVersion := flag.Bool("version", false, "in phiên bản")
	flag.Parse()

	if *showVersion {
		fmt.Println(version)
		return
	}
	if *genToken {
		b := make([]byte, 32)
		if _, err := rand.Read(b); err != nil {
			log.Fatal(err)
		}
		fmt.Println(base64.RawURLEncoding.EncodeToString(b))
		return
	}

	cfg, err := loadConfig(*cfgPath)
	if err != nil {
		log.Fatalf("cấu hình: %v", err)
	}
	if os.Geteuid() != 0 {
		log.Println("cảnh báo: không chạy bằng root, các thao tác hệ thống sẽ thất bại")
	}

	app := &App{
		cfg:    &cfg,
		host:   newHost(),
		docker: newDocker(cfg.DockerSocket),
		certs:  &Certs{},
		jobs:   newJobs(cfg.DataDir),
		guard:  &guard{fail: map[string][]time.Time{}},
	}
	go app.host.run()
	go app.docker.runStats(&cfg)
	if cfg.Telegram.BotToken != "" && cfg.Telegram.ChatID != "" {
		go (&Notifier{app: app}).run()
		log.Println("đã bật cảnh báo Telegram")
	}

	srv := &http.Server{
		Addr:              cfg.Listen,
		Handler:           app.routes(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      90 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	log.Printf("zenix-agent %s nghe tại %s", version, cfg.Listen)
	log.Fatal(srv.ListenAndServe())
}
