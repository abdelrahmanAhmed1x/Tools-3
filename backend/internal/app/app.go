package app

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"strings"
	"time"

	"golang.org/x/crypto/bcrypt"
)

type App struct {
	Config *Config
	DB     *sql.DB
	Server *Server
}

func NewApp() (*App, error) {
	cfg, err := NewConfig()
	if err != nil {
		return nil, fmt.Errorf("load config: %w", err)
	}

	db, err := Connection(cfg.DatabaseURL)
	if err != nil {
		return nil, fmt.Errorf("connect database: %w", err)
	}
	if cfg.DemoPasswordFile != "" {
		if err := rotateSeededPasswords(db, cfg.DemoPasswordFile); err != nil {
			db.Close()
			return nil, fmt.Errorf("rotate seeded passwords: %w", err)
		}
	}

	app := &App{
		Config: cfg,
		DB:     db,
	}

	app.Server = NewServer(cfg, db)

	return app, nil
}

func rotateSeededPasswords(db *sql.DB, path string) error {
	password, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(strings.TrimSpace(string(password))), bcrypt.DefaultCost)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	// Match the original fixture hash so custom passwords survive subsequent deploys.
	_, err = db.ExecContext(ctx, `
		UPDATE users SET password_hash = ?
		WHERE email IN ('admin1@tracking.test', 'admin2@tracking.test', 'courier1@tracking.test',
		                'courier2@tracking.test', 'courier3@tracking.test')
		  AND password_hash = ?`, hash, "$2a$10$.aBiPlTUoEpRN/jqzKAwAuPlta45t7gP4Oj37ssHC4mXbtPA3ByKO")
	return err
}

func (a *App) Run() error {
	return a.Server.Start()
}

func (a *App) Shutdown(ctx context.Context) error {
	defer a.DB.Close()

	return a.Server.Shutdown(ctx)
}
