package main

import (
	"errors"
	"testing"

	"github.com/axisvela/kelivela-open/sdk/go"
)

func TestValidateErrorExpectation(t *testing.T) {
	r := runner{bindings: map[string]binding{}}
	item := step{Expect: expect{Statuses: []int{404}, ErrorCode: "NOT_FOUND"}}
	api := &kelivela.APIError{Status: 404, Code: "NOT_FOUND"}
	if err := r.validate("step", item, result{}, api); err != nil {
		t.Fatal(err)
	}
	item.Expect.Statuses = []int{409}
	if err := r.validate("step", item, result{}, api); err == nil {
		t.Fatal("expected status mismatch")
	}
	item.Expect.Statuses = []int{404}
	item.Expect.ErrorCode = "CONFLICT"
	if err := r.validate("step", item, result{}, api); err == nil {
		t.Fatal("expected code mismatch")
	}
}

func TestValidateSuccessSemantics(t *testing.T) {
	exit := 0
	r := runner{bindings: map[string]binding{"run": {ID: "op-1", Kind: "operation"}}}
	item := step{Expect: expect{
		State: "succeeded", ExitCode: &exit, SameAs: "run",
		Paths: []string{"b", "a"},
	}}
	value := result{ID: "op-1", State: "succeeded", ExitCode: &exit, Paths: []string{"a", "b"}}
	if err := r.validate("step", item, value, nil); err != nil {
		t.Fatal(err)
	}
	value.Paths = []string{"a"}
	if err := r.validate("step", item, value, nil); err == nil {
		t.Fatal("expected path mismatch")
	}
	item.Expect.ErrorCode = "CONFLICT"
	if err := r.validate("step", item, result{}, nil); err == nil {
		t.Fatal("expected missing error")
	}
}

func TestValidateRejectsUnexpectedError(t *testing.T) {
	r := runner{bindings: map[string]binding{}}
	err := errors.New("boom")
	if err := r.validate("step", step{}, result{}, err); err == nil {
		t.Fatal("expected unexpected error")
	}
}
