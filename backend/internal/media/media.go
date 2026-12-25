// Package media knows which files are photos and videos and who accepts them.
package media

import (
	"path"
	"strings"
	"unicode"
)

type kind struct {
	mime   string
	google bool
}

var kinds = map[string]kind{
	"avif": {"image/avif", true}, "bmp": {"image/bmp", true}, "gif": {"image/gif", true},
	"heic": {"image/heic", true}, "heif": {"image/heif", true}, "ico": {"image/x-icon", true},
	"jpg": {"image/jpeg", true}, "jpeg": {"image/jpeg", true}, "png": {"image/png", true},
	"tif": {"image/tiff", true}, "tiff": {"image/tiff", true}, "webp": {"image/webp", true},
	"jxl": {"image/jxl", false}, "jp2": {"image/jp2", false}, "psd": {"image/vnd.adobe.photoshop", false},
	"dng": {"image/x-adobe-dng", true}, "cr2": {"image/x-canon-cr2", true}, "cr3": {"image/x-canon-cr3", true},
	"nef": {"image/x-nikon-nef", true}, "arw": {"image/x-sony-arw", true}, "orf": {"image/x-olympus-orf", true},
	"raf": {"image/x-fuji-raf", true}, "rw2": {"image/x-panasonic-rw2", true}, "pef": {"image/x-pentax-pef", true},
	"srw": {"image/x-samsung-srw", true},

	"3gp": {"video/3gpp", true}, "3g2": {"video/3gpp2", true}, "asf": {"video/x-ms-asf", true},
	"avi": {"video/x-msvideo", true}, "m2t": {"video/mp2t", true}, "m2ts": {"video/mp2t", true},
	"m4v": {"video/x-m4v", true}, "mkv": {"video/x-matroska", true}, "mov": {"video/quicktime", true},
	"mp4": {"video/mp4", true}, "mpg": {"video/mpeg", true}, "mpeg": {"video/mpeg", true},
	"mts": {"video/mp2t", true}, "wmv": {"video/x-ms-wmv", true}, "webm": {"video/webm", false},
}

const (
	googleMaxPhoto = 200 << 20
	googleMaxVideo = 20 << 30
)

func ext(name string) string {
	return strings.ToLower(strings.TrimPrefix(path.Ext(name), "."))
}

// Type returns the media type for a file name, or "" if it is not a photo or video.
func Type(name string) string { return kinds[ext(name)].mime }

// GoogleProblem explains why Google Photos will not take a file, or returns "".
func GoogleProblem(name string, size int64) string {
	k, ok := kinds[ext(name)]
	switch {
	case !ok || !k.google:
		return "Google Photos does not accept this file type"
	case strings.HasPrefix(k.mime, "image/") && size > googleMaxPhoto:
		return "Google Photos does not accept photos over 200 MB"
	case size > googleMaxVideo:
		return "Google Photos does not accept videos over 20 GB"
	}
	return ""
}

// CleanName reduces a client supplied name to a safe base name.
func CleanName(name string) string {
	name = path.Base(strings.ReplaceAll(name, `\`, "/"))
	name = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || r == unicode.ReplacementChar || strings.ContainsRune(`"<>:|?*`, r) {
			return '_'
		}
		return r
	}, strings.ToValidUTF8(name, "_"))
	if name == "." || name == "/" || name == ".." {
		return ""
	}
	if len(name) > 200 {
		e := path.Ext(name)
		if len(e) > 10 {
			e = ""
		}
		name = strings.ToValidUTF8(name[:200-len(e)], "") + e
	}
	return name
}
