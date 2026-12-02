package kelivela

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

var ErrClosed = errors.New("kelivela: closed")

type APIError struct {
	Status      int    `json:"-"`
	Code        string `json:"code"`
	Message     string `json:"message"`
	RequestID   string `json:"requestId,omitempty"`
	OperationID string `json:"operationId,omitempty"`
}

func (e *APIError) Error() string {
	if e == nil {
		return ""
	}
	return fmt.Sprintf("kelivela: %s: %s", e.Code, e.Message)
}

type Client struct {
	baseURL string
	token   string
	http    *http.Client
}

func New(baseURL, token string, httpClient *http.Client) *Client {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 30 * time.Second}
	}
	return &Client{baseURL: strings.TrimRight(baseURL, "/") + "/sandbox/v1", token: token, http: httpClient}
}

func (c *Client) Info(ctx context.Context) (Info, error) {
	var info Info
	err := c.do(ctx, http.MethodGet, "/info", "", nil, &info)
	return info, err
}

func (c *Client) CreateSandbox(ctx context.Context, key string, req CreateSandboxRequest) (Sandbox, error) {
	var sandbox Sandbox
	err := c.do(ctx, http.MethodPost, "/sandboxes", key, req, &sandbox)
	return sandbox, err
}

func (c *Client) GetSandbox(ctx context.Context, id string) (Sandbox, error) {
	var sandbox Sandbox
	err := c.do(ctx, http.MethodGet, "/sandboxes/"+url.PathEscape(id), "", nil, &sandbox)
	return sandbox, err
}

func (c *Client) WaitSandbox(ctx context.Context, id string, timeout time.Duration) (Sandbox, error) {
	deadline := time.Now().Add(timeout)
	for {
		sandbox, err := c.GetSandbox(ctx, id)
		if err != nil {
			return Sandbox{}, err
		}
		switch sandbox.State {
		case "ready", "closed", "failed", "cleanup_unknown":
			return sandbox, nil
		}
		if time.Now().After(deadline) {
			return sandbox, context.DeadlineExceeded
		}
		select {
		case <-ctx.Done():
			return sandbox, ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
}

func (c *Client) AttachSandbox(ctx context.Context, id string) (Sandbox, error) {
	var sandbox Sandbox
	err := c.do(ctx, http.MethodPost, "/sandboxes/"+url.PathEscape(id)+"/attach", "", nil, &sandbox)
	return sandbox, err
}

func (c *Client) CloseSandbox(ctx context.Context, id, key string) (Sandbox, error) {
	var sandbox Sandbox
	err := c.do(ctx, http.MethodPost, "/sandboxes/"+url.PathEscape(id)+"/close", key, nil, &sandbox)
	return sandbox, err
}

func (c *Client) WaitSandboxClosed(ctx context.Context, id string, timeout time.Duration) (Sandbox, error) {
	deadline := time.Now().Add(timeout)
	for {
		sandbox, err := c.GetSandbox(ctx, id)
		if err != nil {
			return Sandbox{}, err
		}
		if sandbox.State == "closed" {
			return sandbox, nil
		}
		if sandbox.State == "cleanup_unknown" || sandbox.State == "failed" {
			return sandbox, nil
		}
		if time.Now().After(deadline) {
			return sandbox, context.DeadlineExceeded
		}
		select {
		case <-ctx.Done():
			return sandbox, ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
}

func (c *Client) do(ctx context.Context, method, path, key string, body, out any) error {
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return err
		}
		reader = bytes.NewReader(raw)
	}
	request, err := http.NewRequestWithContext(ctx, method, c.baseURL+path, reader)
	if err != nil {
		return err
	}
	if c.token != "" {
		request.Header.Set("Authorization", "Bearer "+c.token)
	}
	if body != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	if key != "" {
		request.Header.Set("Idempotency-Key", key)
	}
	response, err := c.http.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	payload, err := io.ReadAll(io.LimitReader(response.Body, 8<<20))
	if err != nil {
		return err
	}
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return parseError(response.StatusCode, payload)
	}
	if out == nil || len(payload) == 0 {
		return nil
	}
	if err := json.Unmarshal(payload, out); err != nil {
		return fmt.Errorf("kelivela: decode response: %w", err)
	}
	return nil
}

func parseError(status int, payload []byte) error {
	var envelope struct {
		Error APIError `json:"error"`
	}
	if json.Unmarshal(payload, &envelope) == nil && envelope.Error.Code != "" {
		envelope.Error.Status = status
		return &envelope.Error
	}
	return &APIError{Status: status, Code: "HTTP_ERROR", Message: strings.TrimSpace(string(payload))}
}
