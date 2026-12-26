// Serves the current Pi image: the first stage over TFTP, the rest over HTTP.
// Read-only, and only on the address it is given.
package main

import (
	"flag"
	"io"
	"log"
	"net/http"
	"os"
	"path"
	"time"

	"github.com/pin/tftp/v3"
)

func main() {
	dir := flag.String("dir", "/data/pi-netboot", "directory holding images/ and current")
	addr := flag.String("addr", "", "address to listen on")
	port := flag.String("http-port", "8069", "HTTP port")
	flag.Parse()
	if *addr == "" {
		log.Fatal("-addr is required, so that this never listens on the internet side")
	}

	// os.Root refuses paths and symlinks that lead outside the directory.
	root, err := os.OpenRoot(*dir)
	if err != nil {
		log.Fatal(err)
	}
	images, err := root.OpenRoot("images")
	if err != nil {
		log.Fatal(err)
	}

	files := http.FileServerFS(images.FS())
	go func() {
		log.Fatal(http.ListenAndServe(*addr+":"+*port, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			log.Printf("http %s: %s started", r.RemoteAddr, r.URL.Path)
			files.ServeHTTP(w, r)
			log.Printf("http %s: %s ended", r.RemoteAddr, r.URL.Path)
		})))
	}()

	server := tftp.NewServer(func(name string, out io.ReaderFrom) error {
		file, err := root.Open(path.Join("current/tftp", path.Clean("/"+name)))
		if err != nil {
			// Often normal: the Pi first tries a folder named after its serial number.
			log.Printf("tftp %s: not found", name)
			return err
		}
		defer file.Close()
		if info, err := file.Stat(); err == nil {
			out.(tftp.OutgoingTransfer).SetSize(info.Size())
		}
		log.Printf("tftp %s: started", name)
		start := time.Now()
		n, err := out.ReadFrom(file)
		log.Printf("tftp %s: %d bytes in %s, error: %v", name, n, time.Since(start).Round(time.Millisecond), err)
		return err
	}, nil)
	// Resend a lost packet after a second, for up to half a minute.
	server.SetTimeout(time.Second)
	server.SetRetries(30)
	server.SetBackoff(func(int) time.Duration { return 0 })
	log.Fatal(server.ListenAndServe(*addr + ":69"))
}
