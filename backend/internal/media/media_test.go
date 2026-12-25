package media

import (
	"strings"
	"testing"
)

func TestCleanName(t *testing.T) {
	for in, want := range map[string]string{
		"../../etc/passwd.jpg": "passwd.jpg", `C:\a\b.JPG`: "b.JPG", "a\r\nX: y.png": "a__X_ y.png",
		"..": "", "": "", "φωτο.jpg": "φωτο.jpg", `a".jpg`: "a_.jpg",
	} {
		if got := CleanName(in); got != want {
			t.Errorf("CleanName(%q)=%q want %q", in, got, want)
		}
	}
	if got := CleanName(strings.Repeat("é", 300) + ".jpg"); len(got) > 200 || !strings.HasSuffix(got, ".jpg") {
		t.Errorf("long name: %q", got)
	}
}

func TestGoogleProblem(t *testing.T) {
	if GoogleProblem("a.JPG", 1) != "" || GoogleProblem("a.mp4", 300<<20) != "" {
		t.Error("accepted types rejected")
	}
	if GoogleProblem("a.jpg", 201<<20) == "" || GoogleProblem("a.webm", 1) == "" || GoogleProblem("a.exe", 1) == "" {
		t.Error("unacceptable file passed")
	}
}
