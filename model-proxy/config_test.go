// Tests for config.go: loading and validating the model-proxy's JSON config.
package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// writeConfig saves JSON text to a temporary config file and returns its path.
func writeConfig(t *testing.T, text string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "config.json")
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

// configJSON builds a config file text with the given mode.
func configJSON(mode string) string {
	return `{"mode":"` + mode + `","listen":":8080","upstream":"http://host.example:11434","credentialSource":"none"}`
}

// TestLoadConfigModes checks that both modes load and an unknown one is refused.
func TestLoadConfigModes(t *testing.T) {
	for _, mode := range []string{"personal", "team"} {
		config, err := LoadConfig(writeConfig(t, configJSON(mode)))
		if err != nil {
			t.Fatalf("mode %q should load, got error: %v", mode, err)
		}
		if config.Mode != mode || config.Listen != ":8080" || config.CredentialSource != "none" {
			t.Fatalf("unexpected config: %+v", config)
		}
	}

	_, err := LoadConfig(writeConfig(t, configJSON("party")))
	if err == nil {
		t.Fatal("mode \"party\" should fail")
	}
	if !strings.Contains(err.Error(), "personal") || !strings.Contains(err.Error(), "team") {
		t.Fatalf("the error should name the valid modes, got: %v", err)
	}
}

// TestLoadConfigRejectsBadValues checks the other validation rules and a missing file.
func TestLoadConfigRejectsBadValues(t *testing.T) {
	bad := map[string]string{
		"relative upstream": `{"mode":"team","listen":":8080","upstream":"host:11434","credentialSource":"none"}`,
		"ftp upstream":      `{"mode":"team","listen":":8080","upstream":"ftp://host/","credentialSource":"none"}`,
		"no listen":         `{"mode":"team","upstream":"http://h:1","credentialSource":"none"}`,
		"not json":          `mode: team`,
		"unknown key":       `{"mode":"team","listen":":1","upstream":"http://h:1","credentialSource":"none","oops":1}`,
	}
	for name, text := range bad {
		if _, err := LoadConfig(writeConfig(t, text)); err == nil {
			t.Errorf("%s should fail", name)
		}
	}
	if _, err := LoadConfig(filepath.Join(t.TempDir(), "missing.json")); err == nil {
		t.Error("a missing file should fail")
	}
}

// TestLoadConfigRejectsTrailingData checks that text after the JSON object is refused.
func TestLoadConfigRejectsTrailingData(t *testing.T) {
	for _, extra := range []string{`{"a":1}`, `junk`} {
		_, err := LoadConfig(writeConfig(t, configJSON("team")+"\n"+extra))
		if err == nil || !strings.Contains(err.Error(), "extra text") {
			t.Errorf("trailing %q should fail with a plain message, got: %v", extra, err)
		}
	}
}
