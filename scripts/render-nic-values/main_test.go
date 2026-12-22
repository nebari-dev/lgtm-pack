package main

import (
	"bytes"
	"strings"
	"testing"
)

func TestRender(t *testing.T) {
	tests := []struct {
		name     string
		template string
		want     string
		wantErr  string
	}{
		{
			name:     "good template takes the proxy route",
			template: "rules:\n{{- if .KubeletDirectScrape }}\n  - nodes/metrics\n{{- else }}\n  - nodes/proxy\n{{- end }}\n",
			want:     "rules:\n  - nodes/proxy\n",
		},
		{
			name:     "unknown field",
			template: "a: 1\nb: {{ .StorageClass }}\n",
			wantErr:  `no entry for key "StorageClass"`,
		},
		{
			name:     "unknown function",
			template: "a: {{ toYaml .KubeletDirectScrape }}\n",
			wantErr:  `function "toYaml" not defined`,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			var out bytes.Buffer
			err := render(strings.NewReader(tt.template), &out)
			if tt.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
					t.Fatalf("error = %v, want one containing %q", err, tt.wantErr)
				}
			} else if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if got := out.String(); got != tt.want {
				t.Errorf("output = %q, want %q", got, tt.want)
			}
		})
	}
}
