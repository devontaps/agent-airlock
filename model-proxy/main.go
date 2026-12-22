// main.go starts the model-proxy: read the config, print the startup line,
// listen. Usage: omp-model-proxy --config /etc/omp-model-proxy/config.json
//
// Logs go to stderr (pod logs capture both stdout and stderr).
package main

import (
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"time"
)

// defaultConfigPath is where the Kubernetes ConfigMap is mounted.
const defaultConfigPath = "/etc/omp-model-proxy/config.json"

// main wires the pieces together and exits non-zero with a plain message on any setup error.
func main() {
	configPath := flag.String("config", defaultConfigPath, "path to the JSON config file")
	flag.Parse()

	// No timestamp: the first line must be the startup line, and the pod's log
	// viewer already adds times.
	logger := log.New(os.Stderr, "", 0)

	config, err := LoadConfig(*configPath)
	if err != nil {
		fail("the model-proxy cannot start: %v. Fix the config file and start it again.", err)
	}
	source, err := NewCredentialSource(config.CredentialSource, config.Mode)
	if err != nil {
		fail("the model-proxy cannot start: %v. Change credentialSource in %s and start it again.", err, *configPath)
	}
	proxy, err := NewProxy(config, source, logger)
	if err != nil {
		fail("the model-proxy cannot start: %v. Fix upstream in %s and start it again.", err, *configPath)
	}

	logger.Println(StartupLine(config, source))

	// ReadHeaderTimeout stops slow clients holding connections open. There is
	// no write timeout, because model answers can stream for minutes.
	server := &http.Server{Addr: config.Listen, Handler: proxy, ReadHeaderTimeout: 10 * time.Second}
	if err := server.ListenAndServe(); err != nil {
		fail("the model-proxy stopped: %v. Check that the address %s is free and start it again.", err, config.Listen)
	}
}

// fail prints a plain message to stderr and exits with a non-zero code.
func fail(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "agent-airlock: "+format+"\n", args...)
	os.Exit(1)
}
