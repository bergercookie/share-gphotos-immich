package vault

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestVault(t *testing.T) {
	path := filepath.Join(t.TempDir(), "keys", "master.key")
	v, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if st, _ := os.Stat(path); st.Mode().Perm() != 0o600 {
		t.Fatalf("key file mode %v", st.Mode())
	}
	sealed := v.Seal("a", []byte("secret"))
	if bytes.Contains(sealed, []byte("secret")) {
		t.Fatal("not encrypted")
	}
	again, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if got, err := again.Unseal("a", sealed); err != nil || string(got) != "secret" {
		t.Fatalf("%q %v", got, err)
	}
	if _, err := again.Unseal("b", sealed); err == nil {
		t.Fatal("a secret opened under another name")
	}
	sealed[len(sealed)-1] ^= 1
	if _, err := again.Unseal("a", sealed); err == nil {
		t.Fatal("tampering went unnoticed")
	}
}
