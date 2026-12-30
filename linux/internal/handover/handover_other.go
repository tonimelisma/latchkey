//go:build !linux

package handover

import "errors"

// To always fails outside Linux.
func To(string, State, []int) error {
	return errors.New("running work can be handed over only on Linux")
}

// Taken is nothing outside Linux.
func Taken() (*State, error) { return nil, nil }
