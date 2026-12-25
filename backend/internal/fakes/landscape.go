package fakes

import (
	"bytes"
	"image"
	"image/color"
	"image/jpeg"
	"math"
	"math/rand/v2"
)

// Landscape paints a layered mountain view, so that screenshots show
// something that looks like a photo.
func Landscape(seed uint64) []byte {
	const w, h = 960, 720
	rng := rand.New(rand.NewPCG(seed, 7)) // #nosec G404 -- pictures, not secrets
	skies := [][3]color.RGBA{
		{{38, 84, 124, 255}, {239, 178, 125, 255}, {44, 48, 62, 255}},
		{{96, 158, 196, 255}, {232, 236, 222, 255}, {38, 74, 58, 255}},
		{{62, 52, 98, 255}, {233, 130, 112, 255}, {36, 26, 48, 255}},
		{{120, 176, 190, 255}, {246, 226, 180, 255}, {92, 64, 44, 255}},
	}
	sky := skies[seed%uint64(len(skies))]
	mix := func(a, b color.RGBA, t float64) color.RGBA {
		f := func(x, y uint8) uint8 { return uint8(float64(x) + (float64(y)-float64(x))*t) }
		return color.RGBA{f(a.R, b.R), f(a.G, b.G), f(a.B, b.B), 255}
	}
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	sunX, sunY := 200+rng.Float64()*560, 160+rng.Float64()*140
	for y := range h {
		for x := range w {
			c := mix(sky[0], sky[1], min(float64(y)/440, 1))
			d := math.Hypot(float64(x)-sunX, float64(y)-sunY)
			c = mix(c, color.RGBA{255, 244, 214, 255}, max(math.Exp(-d/90)*0.8, min(1, max(0, 34-d))))
			img.SetRGBA(x, y, c)
		}
	}
	const layers = 5
	for l := range layers {
		t := float64(l+1) / layers
		base := 330 + t*330
		var freq, phase, amp [6]float64
		for i := range freq {
			freq[i] = (1.2 + rng.Float64()) * math.Pow(1.9, float64(i)) / w * math.Pi
			phase[i] = rng.Float64() * 7
			amp[i] = 95 * (1.2 - t) / math.Pow(1.8, float64(i))
		}
		c := mix(sky[1], sky[2], 0.25+0.75*t)
		for x := range w {
			y := base
			for i := range freq {
				y += math.Sin(float64(x)*freq[i]+phase[i]) * amp[i]
			}
			for yy := max(int(y), 0); yy < h; yy++ {
				img.SetRGBA(x, yy, mix(c, sky[2], min(float64(yy-int(y))/500, 1)))
			}
		}
	}
	var out bytes.Buffer
	_ = jpeg.Encode(&out, img, &jpeg.Options{Quality: 85})
	return out.Bytes()
}
