// Tests for credentials.go: the credential sources.
package main

import (
	"net/http"
	"strings"
	"testing"
)

// TestUnknownCredentialSourceFails checks that an unsupported source is refused and the error lists the supported ones.
func TestUnknownCredentialSourceFails(t *testing.T) {
	_, err := NewCredentialSource("gateway-token", "personal")
	if err == nil {
		t.Fatal("an unsupported source should fail")
	}
	if !strings.Contains(err.Error(), "none") {
		t.Fatalf("the error should list the supported sources, got: %v", err)
	}
}

// TestNoneSourceIsKnown checks that "none" builds and leaves the request alone.
func TestNoneSourceIsKnown(t *testing.T) {
	source, err := NewCredentialSource("none", "personal")
	if err != nil {
		t.Fatal(err)
	}
	if source.Name() != "none" {
		t.Fatalf("name = %q", source.Name())
	}
	request, _ := http.NewRequest("GET", "http://example.invalid/", nil)
	if err := source.Apply(request); err != nil {
		t.Fatal(err)
	}
	if len(request.Header) != 0 {
		t.Fatalf("none must add nothing, got %v", request.Header)
	}
}
