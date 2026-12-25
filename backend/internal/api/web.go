package api

import (
	"html/template"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strings"
)

// CallbackPath is where Google returns the browser after consent.
const CallbackPath = "/api/v1/google/callback"

// The page is opened by Google in whatever browser signed in, which may hold
// no Twofold session. It therefore shows nothing beyond the outcome.
var callbackPage = template.Must(template.New("callback").Parse(`<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Twofold</title>
<style>
:root{color-scheme:light dark;--bg:#e4eaed;--paper:#fbfcfc;--ink:#0b2a45;--blue:#0f4c81;--bad:#b93a1c}
@media(prefers-color-scheme:dark){:root{--bg:#06182a;--paper:#0d2840;--ink:#dcebf4;--blue:#8cc4ea;--bad:#ff9a7d}}
body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--ink);font:17px/1.5 system-ui,sans-serif}
main{display:grid;grid-template-columns:24px 1fr;max-width:460px;margin:24px;background:var(--paper)}
i{background:{{if .Problem}}var(--bad){{else}}var(--blue){{end}}}div{padding:28px}h1{font-size:26px;line-height:1.15;margin:0 0 8px}p{margin:0}
</style></head><body><main><i></i><div>
{{if .Problem}}<h1>Google Photos is not connected</h1><p>{{.Problem}}.</p>{{else}}<h1>Google Photos is connected</h1><p>Close this page and go back to Twofold.</p>{{end}}
</div></main></body></html>`))

func (s *Server) googleCallback(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	_, err := s.Accounts.FinishGoogle(r.Context(), q.Get("state"), q.Get("code"), q.Get("error"))
	var data struct{ Problem string }
	status := http.StatusOK
	if err != nil {
		_, _, data.Problem = s.explain(err)
		status = http.StatusBadRequest
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(status)
	return callbackPage.Execute(w, data)
}

// webApp serves the compiled Flutter app. Unknown paths get index.html,
// because the app does its own routing.
func webApp(dir string) http.Handler {
	files := http.FileServer(http.Dir(dir))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		// Flutter does not put hashes in file names, so browsers must ask
		// again. Unchanged files answer 304.
		w.Header().Set("Cache-Control", "no-cache")
		clean := path.Clean("/" + r.URL.Path)
		st, err := os.Stat(filepath.Join(dir, filepath.FromSlash(clean))) // #nosec G703 -- path.Clean on a rooted path cannot leave dir
		if err != nil || st.IsDir() {
			if strings.Contains(path.Base(clean), ".") {
				http.NotFound(w, r)
				return
			}
			http.ServeFile(w, r, filepath.Join(dir, "index.html"))
			return
		}
		files.ServeHTTP(w, r)
	})
}
