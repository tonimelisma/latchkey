package agent

import (
	"golang.org/x/sys/unix"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// disks is the room of the file systems at paths, each file system once.
func disks(paths []string) []agentproto.Disk {
	var out []agentproto.Disk
	seen := map[any]bool{}
	for _, p := range paths {
		var at unix.Stat_t
		var fs unix.Statfs_t
		if unix.Stat(p, &at) != nil || seen[at.Dev] || unix.Statfs(p, &fs) != nil || fs.Blocks == 0 {
			continue
		}
		seen[at.Dev] = true
		block := int64(fs.Bsize) //nolint:unconvert // its type differs between systems
		out = append(out, agentproto.Disk{
			Path: p, FreeBytes: int64(fs.Bavail) * block, TotalBytes: int64(fs.Blocks) * block, //nolint:gosec // no file system comes near the limit
		})
	}
	return out
}
