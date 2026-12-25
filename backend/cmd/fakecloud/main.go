// Command fakecloud imitates Immich and Google Photos on this machine, for
// browser tests, screenshots and trying the app without real accounts.
package main

import (
	"fmt"
	"log"
	"net/http"
	"os"
	"time"

	"github.com/bergercookie/share-gphotos-immich/backend/internal/fakes"
)

func main() {
	const immichAddr, googleAddr = "127.0.0.1:2283", "127.0.0.1:2284"
	im, gp := fakes.NewImmich(4), fakes.NewGoogle()
	gp.Base = "http://" + googleAddr
	seed := uint64(0)
	if len(os.Args) < 2 || os.Args[1] != "empty" {
		for _, a := range []struct {
			name string
			n    int
		}{{"Crete, September", 9}, {"Family", 6}, {"Allotment", 4}, {"Climbing", 3}} {
			id := im.AddAlbum(a.name)
			for range a.n {
				im.AddPhoto(id, fmt.Sprintf("PXL_20250914_%06d.jpg", 101500+seed*137), fakes.Landscape(seed))
				seed++
			}
		}
	}
	log.Printf("Immich  http://%s  API key: %s", immichAddr, fakes.ImmichKey)
	log.Printf("Google  http://%s  client: %s  secret: %s", googleAddr, fakes.GoogleClientID, fakes.GoogleClientSecret)
	serve := func(addr string, h http.Handler) {
		s := &http.Server{Addr: addr, Handler: h, ReadHeaderTimeout: 5 * time.Second}
		log.Fatal(s.ListenAndServe())
	}
	go serve(googleAddr, gp)
	serve(immichAddr, im)
}
