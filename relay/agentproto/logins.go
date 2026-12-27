package agentproto

import (
	"fmt"
	"log/slog"
	"time"
)

// ReasonSuspended is the reason of a CloseAuthFailed that leaves the pairing alone: the operator
// suspended the account.
const ReasonSuspended = "account suspended"

// LoginsWanted tells a Mac that a Linux server of the same account with the browser on is online, so the Mac sends
// its sign-ins now and after each change on this connection.
type LoginsWanted struct{}

// Logins is every sign-in a Mac holds; it replaces the list a server has, unless that one is
// newer. The relay passes it on and never stores or logs it.
type Logins struct {
	At     time.Time `json:"at"`     // when the owner handed them over or removed them
	Logins []Login   `json:"logins"` // empty: the owner removed them
}

// Login is one of the owner's sign-ins.
type Login struct {
	Title    string `json:"title"`
	Site     string `json:"site"` // the host it was saved for, without "www."
	User     string `json:"user"`
	Password string `json:"password"`
	OTP      string `json:"otp,omitempty"` // the otpauth:// address of its code generator
}

// MessageType implements Message.
func (*LoginsWanted) MessageType() Type { return TypeLoginsWanted }

// MessageType implements Message.
func (*Logins) MessageType() Type { return TypeLogins }

// String keeps a password out of anything that prints the login.
func (l Login) String() string { return "sign-in" }

// GoString does the same for %#v.
func (l Login) GoString() string { return l.String() }

// LogValue does the same for the log.
func (l Login) LogValue() slog.Value { return slog.StringValue(l.String()) }

func validateLogins(m *Logins) error {
	if m.Logins == nil {
		return fmt.Errorf("%w: logins must be a list", ErrProtocolViolation)
	}
	if m.At.IsZero() {
		return fmt.Errorf("%w: logins needs the time they were handed over", ErrProtocolViolation)
	}
	for _, l := range m.Logins {
		if l.Site == "" {
			return fmt.Errorf("%w: a sign-in without a site", ErrProtocolViolation)
		}
	}
	return nil
}
