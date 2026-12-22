// config.go reads and checks the model-proxy's JSON config file.
//
// Why a file: in Kubernetes the file comes from a ConfigMap (key config.json),
// so switching model path is a config change, not a code change.
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
)

// Config is everything the model-proxy needs to know. The JSON keys are
// mode, listen, upstream and credentialSource.
type Config struct {
	// Mode is "personal" or "team". Phase 1 only prints it.
	Mode string `json:"mode"`
	// Listen is the address to listen on, for example ":8080".
	Listen string `json:"listen"`
	// Upstream is the one model server every request goes to.
	Upstream string `json:"upstream"`
	// CredentialSource says where the credential comes from ("none" in Phase 1).
	CredentialSource string `json:"credentialSource"`
}

// LoadConfig reads the JSON file at path and checks every value.
func LoadConfig(path string) (Config, error) {
	var config Config

	data, err := os.ReadFile(path)
	if err != nil {
		return config, fmt.Errorf("could not read the config file %s: %w", path, err)
	}

	// Refuse unknown keys so a typo such as "upstram" is caught, not ignored.
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&config); err != nil {
		return config, fmt.Errorf("the config file %s is not valid: %w", path, err)
	}
	// Anything after the first JSON object (a second object, stray text) is
	// most likely a paste mistake, so refuse it rather than ignore it.
	if decoder.More() {
		return config, fmt.Errorf("the config file %s has extra text after the JSON object. Remove it so the file holds one object only", path)
	}

	if err := config.validate(); err != nil {
		return config, fmt.Errorf("the config file %s has a bad value: %w", path, err)
	}
	return config, nil
}

// validate checks each setting and says which one is wrong and what is allowed.
func (config Config) validate() error {
	if config.Mode != "personal" && config.Mode != "team" {
		return fmt.Errorf("mode is %q, but it must be \"personal\" or \"team\"", config.Mode)
	}
	if config.Listen == "" {
		return fmt.Errorf("listen is empty, but it must be an address such as \":8080\"")
	}
	// Credential source names are checked later by NewCredentialSource, which
	// is the one place that knows which sources exist.
	upstream, err := url.Parse(config.Upstream)
	if err != nil || (upstream.Scheme != "http" && upstream.Scheme != "https") || upstream.Host == "" {
		return fmt.Errorf("upstream is %q, but it must be a full http or https URL such as \"http://omp-ollama:11434\"", config.Upstream)
	}
	return nil
}

// StartupLine is the first line the proxy prints, so the active mode and
// model path are never ambiguous.
func StartupLine(config Config, source CredentialSource) string {
	return fmt.Sprintf("omp-model-proxy: mode=%s credential-source=%s upstream=%s listen=%s",
		config.Mode, source.Name(), config.Upstream, config.Listen)
}
