package updates

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestCheck(t *testing.T) {
	calls := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls++
		_, _ = w.Write([]byte(`[
			{"tag_name":"nightly","name":"Nightly 0.3.0-nightly.202612250200","prerelease":true,"html_url":"n"},
			{"tag_name":"v0.4.0","draft":true},
			{"tag_name":"v0.3.0-rc.1","prerelease":true},
			{"tag_name":"v0.2.0","html_url":"s"},{"tag_name":"v0.1.0"}]`))
	}))
	defer srv.Close()
	c := New(srv.URL)
	for range 2 {
		l, err := c.Check(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		if l.Stable.Version != "0.2.0" || l.Nightly.Version != "0.3.0-nightly.202612250200" {
			t.Fatalf("%+v %+v", l.Stable, l.Nightly)
		}
	}
	if calls != 1 {
		t.Fatalf("asked GitHub %d times", calls)
	}
}
