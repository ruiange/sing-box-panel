package panel

import (
	"mime"
	"net/http"
	"regexp"
	"strconv"
	"strings"
)

// Only Vite's content-hashed URLs are safe to cache across releases.
var versionedPanelAsset = regexp.MustCompile(`^/assets/[^/]+-[a-zA-Z0-9_-]{8}\.(js|css)$`)

func servePanelAsset(w http.ResponseWriter, r *http.Request, dir http.Dir) {
	name := r.URL.Path
	source, err := dir.Open(name)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer source.Close()
	info, err := source.Stat()
	if err != nil || !info.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}

	w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
	w.Header().Add("Vary", "Accept-Encoding")
	// Keep range offsets relative to the original file for resumable downloads.
	if r.Header.Get("Range") == "" {
		for _, encoding := range panelEncodings(r.Header) {
			suffix := ".br"
			if encoding == "gzip" {
				suffix = ".gz"
			}
			file, err := dir.Open(name + suffix)
			if err != nil {
				continue
			}
			defer file.Close()
			compressed, err := file.Stat()
			if err != nil || !compressed.Mode().IsRegular() || compressed.Size() == 0 {
				continue
			}
			w.Header().Set("Content-Encoding", encoding)
			w.Header().Set("Content-Length", strconv.FormatInt(compressed.Size(), 10))
			// ServeContent infers the MIME type from the original asset name.
			http.ServeContent(w, r, name, compressed.ModTime(), file)
			return
		}
	}
	http.ServeContent(w, r, name, info.ModTime(), source)
}

func panelEncodings(header http.Header) []string {
	quality := make(map[string]float64)
	for _, line := range header.Values("Accept-Encoding") {
		for part := range strings.SplitSeq(line, ",") {
			name, params, err := mime.ParseMediaType(part)
			if err != nil {
				continue
			}
			q := 1.0
			if value, ok := params["q"]; ok {
				q, err = strconv.ParseFloat(value, 64)
				if err != nil || !(q >= 0 && q <= 1) {
					q = 0
				}
			}
			quality[name] = q
		}
	}
	var encodings []string
	for _, name := range []string{"br", "gzip"} {
		q, ok := quality[name]
		if !ok {
			q = quality["*"]
		}
		if q > 0 && q >= quality["identity"] {
			quality[name] = q
			encodings = append(encodings, name)
		}
	}
	if len(encodings) == 2 && quality["gzip"] > quality["br"] {
		encodings[0], encodings[1] = encodings[1], encodings[0]
	}
	return encodings
}
