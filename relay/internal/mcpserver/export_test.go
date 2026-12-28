package mcpserver

import "context"

// FileDueReports files the reports that are due by the relay's clock, as SendReports does each minute.
func (s *Server) FileDueReports(ctx context.Context) { s.fileDueReports(ctx) }

// KickReports wakes the sender.
func (s *Server) KickReports() { s.kickReports() }
