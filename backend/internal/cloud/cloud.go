// Package cloud classifies failures of remote photo services, so the sync
// engine can decide whether to retry, wait, or ask the owner for help.
package cloud

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"time"
)

// Kind says what to do about a failure.
type Kind int

const (
	// Transient failures are retried with growing delays.
	Transient Kind = iota
	// Permanent failures concern one file and retrying will not help.
	Permanent
	// Auth failures need the owner to reconnect the service.
	Auth
	// Throttled means the service asked for a pause.
	Throttled
	// Missing means the thing asked for no longer exists.
	Missing
)

// Error is a classified failure with a message fit to show the owner.
type Error struct {
	Kind       Kind
	Message    string
	RetryAfter time.Duration
	Cause      error
}

func (e *Error) Error() string {
	if e.Cause != nil {
		return fmt.Sprintf("%s: %v", e.Message, e.Cause)
	}
	return e.Message
}

func (e *Error) Unwrap() error { return e.Cause }

// KindOf returns the kind of err. Unclassified errors count as transient.
func KindOf(err error) Kind {
	var e *Error
	if errors.As(err, &e) {
		return e.Kind
	}
	return Transient
}

// Message returns the text to show the owner.
func Message(err error) string {
	var e *Error
	if errors.As(err, &e) {
		return e.Message
	}
	return "Something went wrong; details are in the server log"
}

// Unreachable wraps a failed connection attempt.
func Unreachable(service string, err error) *Error {
	return &Error{Kind: Transient, Message: service + " could not be reached", Cause: err}
}

// FromResponse classifies an HTTP error response and closes its body.
func FromResponse(service string, res *http.Response) *Error {
	body, _ := io.ReadAll(io.LimitReader(res.Body, 4<<10))
	_ = res.Body.Close()
	detail := remoteMessage(body)
	e := &Error{Cause: fmt.Errorf("HTTP %d: %s", res.StatusCode, detail)}
	switch c := res.StatusCode; {
	case c == http.StatusUnauthorized:
		e.Kind, e.Message = Auth, service+" no longer accepts the saved credentials"
	case c == http.StatusForbidden:
		e.Kind, e.Message = Auth, service+" refused access"
	case c == http.StatusNotFound:
		e.Kind, e.Message = Missing, service+" could not find it"
	case c == http.StatusTooManyRequests:
		e.Kind, e.Message = Throttled, service+" asked to slow down"
		e.RetryAfter = time.Minute
		if s, err := strconv.Atoi(res.Header.Get("Retry-After")); err == nil && s > 0 && s < 86400 {
			e.RetryAfter = max(30*time.Second, time.Duration(s)*time.Second)
		}
	case c >= 300 && c < 400:
		e.Kind, e.Message = Permanent, service+" redirected the request: use its final address"
	case c == http.StatusRequestTimeout || c >= 500:
		e.Kind, e.Message = Transient, service+" had a temporary problem"
	default:
		e.Kind, e.Message = Permanent, service+" rejected the request"
	}
	if detail != "" && e.Kind != Throttled {
		e.Message += " (" + detail + ")"
	}
	return e
}

func remoteMessage(body []byte) string {
	var v struct {
		Message json.RawMessage `json:"message"`
		Error   json.RawMessage `json:"error"`
	}
	if json.Unmarshal(body, &v) != nil {
		return ""
	}
	for _, raw := range []json.RawMessage{v.Error, v.Message} {
		var nested struct {
			Message string `json:"message"`
		}
		if json.Unmarshal(raw, &nested) == nil && nested.Message != "" {
			return clip(nested.Message)
		}
	}
	for _, raw := range []json.RawMessage{v.Message, v.Error} {
		var s string
		if json.Unmarshal(raw, &s) == nil && s != "" {
			return clip(s)
		}
	}
	return ""
}

func clip(s string) string {
	if r := []rune(s); len(r) > 200 {
		return string(r[:200]) + "…"
	}
	return s
}
