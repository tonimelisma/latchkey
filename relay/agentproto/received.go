package agentproto

import "fmt"

// TypeReceived: added 2026-12-10 (FR-022d, ADR 0239).
const TypeReceived Type = "received"

// FeatureReceived in Hello.Features says the agent sends received for every call it gets.
const FeatureReceived = "received"

// Received says the agent has the call and its log will show it, whatever happens next. Writing
// a call to the socket doesn't prove that: a connection can be dead for up to 45 seconds before
// the relay knows.
type Received struct {
	ID string `json:"id"`
}

func (*Received) MessageType() Type { return TypeReceived }

func validateReceived(r *Received) error {
	if r.ID == "" {
		return fmt.Errorf("%w: received needs an id", ErrProtocolViolation)
	}
	return nil
}
