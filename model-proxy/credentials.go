// credentials.go decides which credential, if any, the proxy adds to a request.
//
// Why a switch: Phase 2 adds "gateway-token" and Phase 3 adds "azure-entra"
// as new cases in NewCredentialSource, without touching the proxy itself.
package main

import (
	"fmt"
	"net/http"
)

// CredentialSource adds the proxy's own credential to a request on its way
// to the upstream. The agent never holds a credential.
type CredentialSource interface {
	// Name is the source's name in the config, for example "none".
	Name() string
	// Apply adds the credential to the outgoing request.
	Apply(request *http.Request) error
}

// noneSource is the Phase 1 source: a local model server needs no credential.
type noneSource struct{}

// Name returns the source's config name.
func (noneSource) Name() string { return "none" }

// Apply adds nothing, on purpose.
func (noneSource) Apply(request *http.Request) error { return nil }

// NewCredentialSource builds the source called name. The mode is passed in
// so Phase 2 can refuse "gateway-token" in team mode; Phase 1 ignores it.
func NewCredentialSource(name string, mode string) (CredentialSource, error) {
	switch name {
	case "none":
		return noneSource{}, nil
	default:
		return nil, fmt.Errorf("credential source %q is not supported in this version; the supported sources are: none", name)
	}
}
