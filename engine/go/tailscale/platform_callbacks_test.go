//go:build cgo && !openharmony

package main

import (
	"testing"

	"tailscale.com/ipn"
)

func TestCallbackStateStoreUsesDeleteOnlyForNilValue(t *testing.T) {
	var (
		setKeys    []string
		setValues  [][]byte
		deleteKeys []string
	)
	callbacks := &platformCallbacks{
		testSecureSetSink: func(key string, value []byte) int32 {
			setKeys = append(setKeys, key)
			valueCopy := make([]byte, len(value))
			copy(valueCopy, value)
			setValues = append(setValues, valueCopy)
			return resultOK
		},
		testSecureDeleteSink: func(key string) int32 {
			deleteKeys = append(deleteKeys, key)
			return resultOK
		},
	}
	store := &callbackStateStore{callbacks: callbacks}

	if err := store.WriteState(ipn.StateKey("_profile-a"), nil); err != nil {
		t.Fatal(err)
	}
	if len(deleteKeys) != 1 || deleteKeys[0] != "_profile-a" {
		t.Fatalf("delete calls = %v", deleteKeys)
	}
	if len(setKeys) != 0 {
		t.Fatalf("nil state unexpectedly called set: %v", setKeys)
	}

	empty := make([]byte, 0)
	if err := store.WriteState(ipn.StateKey("_profile-empty"), empty); err != nil {
		t.Fatal(err)
	}
	if len(setKeys) != 1 || setKeys[0] != "_profile-empty" ||
		setValues[0] == nil || len(setValues[0]) != 0 {
		t.Fatalf("non-nil empty state did not call set: %v %#v", setKeys, setValues)
	}
	if len(deleteKeys) != 1 {
		t.Fatalf("non-nil empty state unexpectedly called delete: %v", deleteKeys)
	}

	if err := store.WriteState(ipn.StateKey("_profile-data"), []byte{1, 2, 3}); err != nil {
		t.Fatal(err)
	}
	if len(setKeys) != 2 || setKeys[1] != "_profile-data" ||
		string(setValues[1]) != string([]byte{1, 2, 3}) {
		t.Fatalf("state set calls = %v %#v", setKeys, setValues)
	}
}
