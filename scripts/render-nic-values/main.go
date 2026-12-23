// Command render-nic-values renders one of Nebari Infrastructure Core's (NIC)
// values templates: the template on stdin, the values file on stdout.
//
// It supplies only the fields listed in data. A template that names any other
// field, or a function only NIC defines, fails: extend this program on purpose.
package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"text/template"
)

// data returns the values for NIC's local (kind) provider.
func data() map[string]any {
	return map[string]any{"KubeletDirectScrape": false}
}

// render writes nothing to w unless the whole template renders.
func render(r io.Reader, w io.Writer) error {
	src, err := io.ReadAll(r)
	if err != nil {
		return fmt.Errorf("read template: %w", err)
	}
	tmpl, err := template.New("values").Option("missingkey=error").Parse(string(src))
	if err != nil {
		return fmt.Errorf("parse template: %w", err)
	}
	var out bytes.Buffer
	if err := tmpl.Execute(&out, data()); err != nil {
		return fmt.Errorf("render template: %w", err)
	}
	if _, err := w.Write(out.Bytes()); err != nil {
		return fmt.Errorf("write output: %w", err)
	}
	return nil
}

func main() {
	if err := render(os.Stdin, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "render-nic-values:", err)
		os.Exit(1)
	}
}
