package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"sort"
	"strings"
	"time"

	"github.com/axisvela/kelivela-open/sdk/go"
)

type fixture struct {
	Actors    []string   `json:"actors"`
	Scenarios []scenario `json:"scenarios"`
}

type scenario struct {
	ID      string `json:"id"`
	Actor   string `json:"actor"`
	Steps   []step `json:"steps"`
	Finally []step `json:"finally"`
}

type step struct {
	Op        string          `json:"op"`
	Actor     string          `json:"actor"`
	Key       string          `json:"key"`
	SaveAs    string          `json:"saveAs"`
	Request   json.RawMessage `json:"request"`
	Sandbox   string          `json:"sandbox"`
	Operation string          `json:"operation"`
	Path      string          `json:"path"`
	Recursive bool            `json:"recursive"`
	IfBound   bool            `json:"ifBound"`
	Wait      wait            `json:"wait"`
	Expect    expect          `json:"expect"`
}

type wait struct {
	TimeoutMS      int `json:"timeoutMs"`
	PollIntervalMS int `json:"pollIntervalMs"`
}

type expect struct {
	Statuses      []int    `json:"statuses"`
	ErrorCode     string   `json:"errorCode"`
	State         string   `json:"state"`
	ExitCode      *int     `json:"exitCode"`
	SameAs        string   `json:"sameAs"`
	Paths         []string `json:"paths"`
	ContentBase64 string   `json:"contentBase64"`
}

type result struct {
	ID            string
	State         string
	ExitCode      *int
	Paths         []string
	ContentBase64 string
	Status        int
	ErrorCode     string
}

type binding struct {
	ID   string
	Kind string
}

type runner struct {
	clients  map[string]*kelivela.Client
	bindings map[string]binding
	runID    string
	scenario string
}

type runnerError struct {
	message string
}

func (e runnerError) Error() string { return e.message }

func newRunID() string {
	data := make([]byte, 8)
	if _, err := rand.Read(data); err != nil {
		panic("conformance: entropy source failed")
	}
	return hex.EncodeToString(data)
}

func (r *runner) client(name string) (*kelivela.Client, error) {
	client, ok := r.clients[name]
	if !ok {
		return nil, runnerError{message: "unknown actor " + name}
	}
	return client, nil
}

func (r *runner) sandbox(alias string) (string, error) {
	value, ok := r.bindings[alias]
	if !ok || value.Kind != "sandbox" {
		return "", runnerError{message: "unbound sandbox " + alias}
	}
	return value.ID, nil
}

func (r *runner) operation(alias string) (string, error) {
	value, ok := r.bindings[alias]
	if !ok || value.Kind != "operation" {
		return "", runnerError{message: "unbound operation " + alias}
	}
	return value.ID, nil
}

func (r *runner) key(scenario, key string) string {
	if key == "" {
		return ""
	}
	return r.runID + ":" + scenario + ":" + key
}

func apiError(err error) (*kelivela.APIError, bool) {
	var api *kelivela.APIError
	if errors.As(err, &api) {
		return api, true
	}
	return nil, false
}

func (r *runner) execute(ctx context.Context, item step, sandboxID, operationID string) (result, error) {
	client, err := r.client(item.Actor)
	if err != nil {
		return result{}, err
	}
	switch item.Op {
	case "createSandbox":
		var request kelivela.CreateSandboxRequest
		if err := json.Unmarshal(item.Request, &request); err != nil {
			return result{}, err
		}
		value, err := client.CreateSandbox(ctx, r.key(r.scenario, item.Key), request)
		return result{ID: value.ID, State: value.State, Status: 202}, err
	case "getSandbox":
		value, err := client.GetSandbox(ctx, sandboxID)
		return result{ID: value.ID, State: value.State, Status: 200}, err
	case "attachSandbox":
		value, err := client.AttachSandbox(ctx, sandboxID)
		return result{ID: value.ID, State: value.State, Status: 200}, err
	case "closeSandbox":
		value, err := client.CloseSandbox(ctx, sandboxID, r.key(r.scenario, item.Key))
		return result{ID: value.ID, State: value.State, Status: 202}, err
	case "writeFile":
		var request struct {
			ContentBase64 string `json:"contentBase64"`
		}
		if err := json.Unmarshal(item.Request, &request); err != nil {
			return result{}, err
		}
		data, err := base64.StdEncoding.DecodeString(request.ContentBase64)
		if err != nil {
			return result{}, err
		}
		value, err := client.WriteFile(ctx, sandboxID, item.Path, data, "")
		return result{ID: value.Path, Status: 200}, err
	case "readFile":
		data, value, err := client.ReadFile(ctx, sandboxID, item.Path)
		return result{
			ID: value.Path, ContentBase64: base64.StdEncoding.EncodeToString(data), Status: 200,
		}, err
	case "listEntries":
		entries, err := client.ListEntries(ctx, sandboxID, item.Path)
		paths := make([]string, 0, len(entries))
		for _, entry := range entries {
			paths = append(paths, entry.Path)
		}
		return result{Paths: paths, Status: 200}, err
	case "deleteFile":
		err := client.DeleteFile(ctx, sandboxID, item.Path, item.Recursive)
		return result{Status: 204}, err
	case "submitOperation":
		var request kelivela.SubmitOperationRequest
		if err := json.Unmarshal(item.Request, &request); err != nil {
			return result{}, err
		}
		value, err := client.SubmitOperation(ctx, sandboxID, r.key(r.scenario, item.Key), request)
		return result{ID: value.ID, State: value.State, Status: 202}, err
	case "getOperation":
		value, err := client.GetOperation(ctx, operationID)
		return operationResult(value), err
	case "cancelOperation":
		value, err := client.CancelOperation(ctx, operationID, r.key(r.scenario, item.Key))
		return operationResult(value), err
	default:
		return result{}, runnerError{message: "unknown step " + item.Op}
	}
}

func operationResult(value kelivela.Operation) result {
	return result{ID: value.ID, State: value.State, ExitCode: value.ExitCode, Status: 200}
}

func (r *runner) waitSandbox(ctx context.Context, item step, sandboxID string) (result, error) {
	client, err := r.client(item.Actor)
	if err != nil {
		return result{}, err
	}
	timeout := time.Duration(item.Wait.TimeoutMS) * time.Millisecond
	value, err := client.WaitSandbox(ctx, sandboxID, timeout)
	return result{ID: value.ID, State: value.State, Status: 200}, err
}

func (r *runner) waitOperation(ctx context.Context, item step, operationID string) (result, error) {
	client, err := r.client(item.Actor)
	if err != nil {
		return result{}, err
	}
	timeout := time.Duration(item.Wait.TimeoutMS) * time.Millisecond
	value, err := client.WaitOperation(ctx, operationID, timeout)
	return operationResult(value), err
}

func (r *runner) step(ctx context.Context, item step) (result, error) {
	actor := item.Actor
	if actor == "" {
		return result{}, runnerError{message: "step actor is required"}
	}
	item.Actor = actor
	var sandboxID, operationID string
	if item.Sandbox != "" {
		value, err := r.sandbox(item.Sandbox)
		if err != nil {
			return result{}, err
		}
		sandboxID = value
	}
	if item.Operation != "" {
		value, err := r.operation(item.Operation)
		if err != nil {
			return result{}, err
		}
		operationID = value
	}
	switch item.Op {
	case "waitSandbox":
		return r.waitSandbox(ctx, item, sandboxID)
	case "waitOperation":
		return r.waitOperation(ctx, item, operationID)
	default:
		return r.execute(ctx, item, sandboxID, operationID)
	}
}

func (r *runner) validate(label string, item step, value result, err error) error {
	if err != nil {
		api, ok := apiError(err)
		if !ok {
			return runnerError{message: label + ": " + err.Error()}
		}
		if len(item.Expect.Statuses) > 0 && !containsStatus(item.Expect.Statuses, api.Status) {
			return runnerError{message: fmt.Sprintf("%s: status %d, want %v", label, api.Status, item.Expect.Statuses)}
		}
		if item.Expect.ErrorCode != "" && api.Code != item.Expect.ErrorCode {
			return runnerError{message: fmt.Sprintf("%s: error code %s, want %s", label, api.Code, item.Expect.ErrorCode)}
		}
		if item.Expect.ErrorCode == "" {
			return runnerError{message: label + ": " + api.Error()}
		}
		return nil
	}
	if item.Expect.ErrorCode != "" {
		return runnerError{message: label + ": expected error " + item.Expect.ErrorCode}
	}
	if item.Expect.State != "" && value.State != item.Expect.State {
		return runnerError{message: fmt.Sprintf("%s: state %s, want %s", label, value.State, item.Expect.State)}
	}
	if item.Expect.ExitCode != nil && (value.ExitCode == nil || *value.ExitCode != *item.Expect.ExitCode) {
		return runnerError{message: fmt.Sprintf("%s: exitCode differs", label)}
	}
	if item.Expect.SameAs != "" {
		expected, ok := r.bindings[item.Expect.SameAs]
		if !ok || expected.ID != value.ID {
			return runnerError{message: fmt.Sprintf("%s: id %s differs from %s", label, value.ID, item.Expect.SameAs)}
		}
	}
	if item.Expect.Paths != nil {
		actual := append([]string(nil), value.Paths...)
		wanted := append([]string(nil), item.Expect.Paths...)
		sort.Strings(actual)
		sort.Strings(wanted)
		if strings.Join(actual, "\x00") != strings.Join(wanted, "\x00") {
			return runnerError{message: fmt.Sprintf("%s: paths %v, want %v", label, actual, wanted)}
		}
	}
	if item.Expect.ContentBase64 != "" && value.ContentBase64 != item.Expect.ContentBase64 {
		return runnerError{message: label + ": content mismatch"}
	}
	return nil
}

func containsStatus(statuses []int, status int) bool {
	for _, candidate := range statuses {
		if candidate == status {
			return true
		}
	}
	return false
}

func (r *runner) runScenario(ctx context.Context, item scenario) error {
	r.scenario = item.ID
	for index, step := range item.Steps {
		if step.Actor == "" {
			step.Actor = item.Actor
		}
		value, err := r.step(ctx, step)
		label := fmt.Sprintf("%s/step/%d", item.ID, index+1)
		if err := r.validate(label, step, value, err); err != nil {
			return err
		}
		if step.SaveAs != "" {
			kind := "sandbox"
			if step.Op == "submitOperation" {
				kind = "operation"
			}
			if value.ID == "" {
				return runnerError{message: label + ": saveAs without resource id"}
			}
			r.bindings[step.SaveAs] = binding{ID: value.ID, Kind: kind}
		}
	}
	return nil
}

func (r *runner) cleanup(ctx context.Context, item scenario) []string {
	r.scenario = item.ID
	var failures []string
	for index, step := range item.Finally {
		if step.IfBound {
			if _, ok := r.bindings[step.Sandbox]; !ok {
				continue
			}
		}
		if step.Actor == "" {
			step.Actor = item.Actor
		}
		value, err := r.step(ctx, step)
		label := fmt.Sprintf("%s/finally-%d", item.ID, index+1)
		if err := r.validate(label, step, value, err); err != nil {
			failures = append(failures, err.Error())
		}
	}
	return failures
}

func main() {
	baseURL := flag.String("base-url", "", "KELIVELA service base URL")
	fixturesPath := flag.String("fixtures", "", "scenario fixture path")
	scenarioFilter := flag.String("scenario", "", "comma-separated scenario ids")
	actorFlags := flag.String("actor", "", "comma-separated NAME=TOKEN actors")
	flag.Parse()
	if *baseURL == "" || *fixturesPath == "" {
		fmt.Fprintln(os.Stderr, "base-url and fixtures are required")
		os.Exit(2)
	}
	raw, err := os.ReadFile(*fixturesPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	var data fixture
	if err := json.Unmarshal(raw, &data); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	tokens := map[string]string{}
	for _, item := range strings.Split(*actorFlags, ",") {
		if item == "" {
			continue
		}
		name, token, ok := strings.Cut(item, "=")
		if !ok || name == "" || token == "" {
			fmt.Fprintln(os.Stderr, "actor must be NAME=TOKEN")
			os.Exit(2)
		}
		tokens[name] = token
	}
	if len(tokens) != len(data.Actors) {
		fmt.Fprintf(os.Stderr, "actors must be %v\n", data.Actors)
		os.Exit(1)
	}
	for _, name := range data.Actors {
		if tokens[name] == "" {
			fmt.Fprintf(os.Stderr, "actors must be %v\n", data.Actors)
			os.Exit(1)
		}
	}
	selected := map[string]bool{}
	for _, name := range strings.Split(*scenarioFilter, ",") {
		if name != "" {
			selected[name] = true
		}
	}
	var failures []string
	for _, item := range data.Scenarios {
		if len(selected) > 0 && !selected[item.ID] {
			continue
		}
		r := runner{clients: map[string]*kelivela.Client{}, bindings: map[string]binding{}, runID: newRunID()}
		for name, token := range tokens {
			r.clients[name] = kelivela.New(*baseURL, token, nil)
		}
		ctx := context.Background()
		err := r.runScenario(ctx, item)
		if err != nil {
			fmt.Printf("FAIL %s: %v\n", item.ID, err)
		} else {
			fmt.Printf("PASS %s\n", item.ID)
		}
		cleanup := r.cleanup(ctx, item)
		if len(cleanup) > 0 {
			fmt.Printf("FAIL %s cleanup: %s\n", item.ID, strings.Join(cleanup, "; "))
			if err == nil {
				err = runnerError{message: "cleanup failed"}
			}
		}
		if err != nil {
			failures = append(failures, item.ID)
		}
	}
	if len(failures) > 0 {
		fmt.Printf("failed: %s\n", strings.Join(failures, ", "))
		os.Exit(1)
	}
	fmt.Println("all client scenarios passed via Go SDK")
}
