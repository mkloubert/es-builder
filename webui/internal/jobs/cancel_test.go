// EmuStation Builder
// Copyright (C) 2026  Marcel Joachim Kloubert
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

package jobs

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

func TestOptionsSetCancelableStepsAndLink(t *testing.T) {
	q, _ := NewQueue("")
	plain := q.Submit("k", "x", func(ctx context.Context, r Reporter) error { return nil })
	if plain.Cancelable || !plain.Steps || plain.Link != "" {
		t.Fatalf("defaults: %+v", plain)
	}
	j := q.Submit("k", "x", func(ctx context.Context, r Reporter) error { return nil },
		Cancelable(), NoSteps(), WithLink("/games"))
	if !j.Cancelable || j.Steps || j.Link != "/games" {
		t.Fatalf("options: %+v", j)
	}
}

func TestCancelQueuedJobNeverRuns(t *testing.T) {
	q, _ := NewQueue("")
	ran := false
	j := q.Submit("k", "x", func(ctx context.Context, r Reporter) error { ran = true; return nil }, Cancelable())
	if err := q.Cancel(j.ID); err != nil {
		t.Fatal(err)
	}
	got, _ := q.Get(j.ID)
	if got.Status != StatusAborted || got.Err != "" {
		t.Fatalf("got %+v", got)
	}
	startRun(t, q)
	last := q.Submit("k", "y", func(ctx context.Context, r Reporter) error { return nil })
	waitStatus(t, q, last.ID, StatusDone)
	if ran {
		t.Fatal("canceled job ran")
	}
}

func TestCancelRunningJob(t *testing.T) {
	q, _ := NewQueue("")
	startRun(t, q)
	started := make(chan struct{})
	j := q.Submit("k", "x", func(ctx context.Context, r Reporter) error {
		close(started)
		<-ctx.Done()
		return ctx.Err()
	}, Cancelable())
	<-started
	if err := q.Cancel(j.ID); err != nil {
		t.Fatal(err)
	}
	got := waitStatus(t, q, j.ID, StatusAborted)
	if got.Err != "" {
		t.Fatalf("err %q", got.Err)
	}
	if last := got.Log[len(got.Log)-1]; last != "Stopped by the user." {
		t.Fatalf("last log line %q", last)
	}
	// the queue goes on with the next job
	n := q.Submit("k", "y", func(ctx context.Context, r Reporter) error { return nil })
	waitStatus(t, q, n.ID, StatusDone)
}

func TestCancelRunningJobThatEndsWithOtherError(t *testing.T) {
	q, _ := NewQueue("")
	startRun(t, q)
	started := make(chan struct{})
	j := q.Submit("k", "x", func(ctx context.Context, r Reporter) error {
		close(started)
		<-ctx.Done()
		return errors.New("killed")
	}, Cancelable())
	<-started
	_ = q.Cancel(j.ID)
	if got := waitStatus(t, q, j.ID, StatusAborted); got.Err != "" {
		t.Fatalf("a stop by the user is not an error: %q", got.Err)
	}
}

func TestCancelRefusals(t *testing.T) {
	q, _ := NewQueue("")
	apt := q.Submit("apt", "x", func(ctx context.Context, r Reporter) error { return nil })
	if err := q.Cancel(apt.ID); !errors.Is(err, ErrNotCancelable) {
		t.Fatalf("err %v", err)
	}
	if got, _ := q.Get(apt.ID); got.Status != StatusQueued {
		t.Fatalf("status %s", got.Status)
	}
	if err := q.Cancel("nope"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("err %v", err)
	}
	startRun(t, q)
	done := q.Submit("k", "x", func(ctx context.Context, r Reporter) error { return nil }, Cancelable())
	waitStatus(t, q, done.ID, StatusDone)
	if err := q.Cancel(done.ID); !errors.Is(err, ErrFinished) {
		t.Fatalf("err %v", err)
	}
	if got, _ := q.Get(done.ID); got.Status != StatusDone {
		t.Fatalf("status %s", got.Status)
	}
}

func TestRunningListsUnfinishedNewestFirst(t *testing.T) {
	q, _ := NewQueue("")
	a := q.Submit("k", "a", func(ctx context.Context, r Reporter) error { return nil })
	b := q.Submit("k", "b", func(ctx context.Context, r Reporter) error { return nil }, Cancelable())
	_ = q.Cancel(b.ID)
	c := q.Submit("k", "c", func(ctx context.Context, r Reporter) error { return nil })
	got := q.Running()
	if len(got) != 2 || got[0].ID != c.ID || got[1].ID != a.ID {
		ids := []string{}
		for _, j := range got {
			ids = append(ids, j.Title)
		}
		t.Fatalf("running %s", strings.Join(ids, ","))
	}
}

// A Cancel between nextQueued and execute (no lock between them) must win:
// the job stays aborted, its function never runs, and nothing panics.
func TestCancelBetweenPickAndExecute(t *testing.T) {
	q, _ := NewQueue("")
	ran := false
	job := q.Submit("scrape", "t", func(ctx context.Context, r Reporter) error {
		ran = true
		return nil
	}, Cancelable())
	e := q.nextQueued()
	if e == nil {
		t.Fatal("no queued job")
	}
	if err := q.Cancel(job.ID); err != nil {
		t.Fatal(err)
	}
	q.execute(context.Background(), e)
	j, _ := q.Get(job.ID)
	if ran || j.Status != StatusAborted || j.Err != "" {
		t.Fatalf("ran=%v status=%s err=%q", ran, j.Status, j.Err)
	}
}

// Jobs saved by an older version have no "steps" key: they had real progress.
func TestJobStepsDefaultForOldState(t *testing.T) {
	var j Job
	if err := json.Unmarshal([]byte(`{"id":"a","kind":"scrape","status":"done"}`), &j); err != nil {
		t.Fatal(err)
	}
	if !j.Steps {
		t.Error("old job without steps key: Steps false")
	}
	if err := json.Unmarshal([]byte(`{"id":"b","kind":"apt","status":"done","steps":false}`), &j); err != nil {
		t.Fatal(err)
	}
	if j.Steps || j.ID != "b" || j.Kind != "apt" {
		t.Errorf("got %+v", j)
	}
}
