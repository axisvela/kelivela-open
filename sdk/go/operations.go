package kelivela

import (
	"context"
	"net/http"
	"net/url"
	"time"
)

func (c *Client) SubmitOperation(ctx context.Context, sandboxID, key string, req SubmitOperationRequest) (Operation, error) {
	var operation Operation
	path := "/sandboxes/" + url.PathEscape(sandboxID) + "/operations"
	err := c.do(ctx, http.MethodPost, path, key, req, &operation)
	return operation, err
}

func (c *Client) GetOperation(ctx context.Context, id string) (Operation, error) {
	var operation Operation
	err := c.do(ctx, http.MethodGet, "/operations/"+url.PathEscape(id), "", nil, &operation)
	return operation, err
}

func (c *Client) CancelOperation(ctx context.Context, id, key string) (Operation, error) {
	var operation Operation
	err := c.do(ctx, http.MethodPost, "/operations/"+url.PathEscape(id)+"/cancel", key, nil, &operation)
	return operation, err
}

func (c *Client) WaitOperation(ctx context.Context, id string, timeout time.Duration) (Operation, error) {
	deadline := time.Now().Add(timeout)
	for {
		operation, err := c.GetOperation(ctx, id)
		if err != nil {
			return Operation{}, err
		}
		if operation.Terminal() {
			return operation, nil
		}
		if time.Now().After(deadline) {
			return operation, context.DeadlineExceeded
		}
		select {
		case <-ctx.Done():
			return operation, ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
}
