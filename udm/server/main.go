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

	go func() {
		log.Fatal(http.ListenAndServe(*addr+":"+*port, http.FileServerFS(images.FS())))
	}()

	server := tftp.NewServer(func(name string, out io.ReaderFrom) error {
		file, err := root.Open(path.Join("current/tftp", path.Clean("/"+name)))
		if err != nil {
			return err // expected: the Pi first tries a folder named after its serial number
		}
		defer file.Close()
		if info, err := file.Stat(); err == nil {
			out.(tftp.OutgoingTransfer).SetSize(info.Size())
		}
		n, err := out.ReadFrom(file)
		log.Printf("tftp %s: %d bytes, error: %v", name, n, err)
		return err
	}, nil)
	server.SetTimeout(5 * time.Second)
	log.Fatal(server.ListenAndServe(*addr + ":69"))
}
