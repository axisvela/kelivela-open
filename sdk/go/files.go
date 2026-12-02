package kelivela

import (
	"context"
	"encoding/base64"
	"net/http"
	"net/url"
)

func (c *Client) ReadFile(ctx context.Context, sandboxID, target string) ([]byte, FileEntry, error) {
	var content FileContent
	path := "/sandboxes/" + url.PathEscape(sandboxID) + "/files?" + url.Values{"path": []string{target}}.Encode()
	if err := c.do(ctx, http.MethodGet, path, "", nil, &content); err != nil {
		return nil, FileEntry{}, err
	}
	data, err := base64.StdEncoding.Strict().DecodeString(content.ContentBase64)
	if err != nil {
		return nil, FileEntry{}, err
	}
	return data, FileEntry{
		Path: content.Path, Name: content.Name, Size: content.Size, Version: content.Version,
	}, nil
}

func (c *Client) WriteFile(ctx context.Context, sandboxID, target string, data []byte, expectedVersion string) (FileEntry, error) {
	var entry FileEntry
	body := map[string]string{"contentBase64": base64.StdEncoding.EncodeToString(data)}
	if expectedVersion != "" {
		body["expectedVersion"] = expectedVersion
	}
	path := "/sandboxes/" + url.PathEscape(sandboxID) + "/files?" + url.Values{"path": []string{target}}.Encode()
	err := c.do(ctx, http.MethodPut, path, "", body, &entry)
	return entry, err
}

func (c *Client) ListEntries(ctx context.Context, sandboxID, target string) ([]FileEntry, error) {
	var response struct {
		Entries []FileEntry `json:"entries"`
	}
	path := "/sandboxes/" + url.PathEscape(sandboxID) + "/entries?" + url.Values{"path": []string{target}}.Encode()
	if err := c.do(ctx, http.MethodGet, path, "", nil, &response); err != nil {
		return nil, err
	}
	return response.Entries, nil
}

func (c *Client) DeleteFile(ctx context.Context, sandboxID, target string, recursive bool) error {
	query := url.Values{"path": []string{target}}
	if recursive {
		query.Set("recursive", "true")
	}
	path := "/sandboxes/" + url.PathEscape(sandboxID) + "/files?" + query.Encode()
	return c.do(ctx, http.MethodDelete, path, "", nil, nil)
}
