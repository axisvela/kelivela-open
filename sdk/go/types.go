package kelivela

import "time"

type Controls struct {
	Network   string `json:"network"`
	Isolation string `json:"isolation"`
}

type Limits struct {
	MaxFileBytes     int64 `json:"maxFileBytes"`
	MaxOutputBytes   int64 `json:"maxOutputBytes"`
	CommandTimeoutMS int64 `json:"commandTimeoutMs"`
}

type CreateSandboxRequest struct {
	TemplateID      string   `json:"templateId"`
	TemplateVersion string   `json:"templateVersion"`
	TTLSeconds      int64    `json:"ttlSeconds"`
	Capabilities    []string `json:"capabilities"`
	Requirements    Controls `json:"requirements"`
}

type Sandbox struct {
	ID              string     `json:"id"`
	State           string     `json:"state"`
	Revision        int64      `json:"revision"`
	TemplateID      string     `json:"templateId"`
	TemplateVersion string     `json:"templateVersion"`
	CreatedAt       time.Time  `json:"createdAt"`
	ExpiresAt       *time.Time `json:"expiresAt,omitempty"`
	ClosedAt        *time.Time `json:"closedAt,omitempty"`
	Capabilities    []string   `json:"capabilities"`
	Limits          Limits     `json:"limits"`
	Controls        *Controls  `json:"controls,omitempty"`
}

type FileEntry struct {
	Path    string `json:"path"`
	Name    string `json:"name"`
	IsDir   bool   `json:"isDir"`
	Size    int64  `json:"size"`
	Version string `json:"version,omitempty"`
}

type FileContent struct {
	Path          string `json:"path"`
	Name          string `json:"name"`
	Size          int64  `json:"size"`
	Version       string `json:"version,omitempty"`
	ContentBase64 string `json:"contentBase64"`
}

type SubmitOperationRequest struct {
	Kind           string   `json:"kind"`
	Argv           []string `json:"argv"`
	Dir            string   `json:"dir,omitempty"`
	TimeoutMS      int64    `json:"timeoutMs,omitempty"`
	MaxOutputBytes int64    `json:"maxOutputBytes,omitempty"`
}

type Operation struct {
	ID           string    `json:"id"`
	SandboxID    string    `json:"sandboxId"`
	Kind         string    `json:"kind"`
	State        string    `json:"state"`
	Revision     int64     `json:"revision"`
	StopEvidence string    `json:"stopEvidence,omitempty"`
	ExitCode     *int      `json:"exitCode,omitempty"`
	Stdout       string    `json:"stdout,omitempty"`
	Stderr       string    `json:"stderr,omitempty"`
	Truncated    bool      `json:"truncated,omitempty"`
	Error        *APIError `json:"error,omitempty"`
	CreatedAt    time.Time `json:"createdAt"`
	UpdatedAt    time.Time `json:"updatedAt"`
}

type Info struct {
	ProtocolVersion string   `json:"protocolVersion"`
	Capabilities    []string `json:"capabilities"`
}

func (o Operation) Terminal() bool {
	switch o.State {
	case "succeeded", "failed", "canceled", "outcome_unknown":
		return true
	default:
		return false
	}
}
