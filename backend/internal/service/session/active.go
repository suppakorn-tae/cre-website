package session

import (
	"context"
	"fmt"
	"strconv"
	"time"
)

// activeBatch caps the keys of one MGET.
const activeBatch = 500

// CountActive returns how many of the given accounts have a live session
// that was used at or after since (the admin overview, FR-58). A session's
// last use is recorded at most once per TouchEvery, so the count is exact to
// that step. Without a registry (no idle timeout) nothing is tracked and the
// count is 0. It reads only the registry: no device data leaves this package.
func (s *Service) CountActive(ctx context.Context, accountIDs []string, since time.Time) (int, error) {
	if s.reg == nil || len(accountIDs) == 0 {
		return 0, nil
	}
	var keys []string
	var owner []int // owner[i] is the index in accountIDs of keys[i]
	for i, acc := range accountIDs {
		m, err := s.reg.HGetAll(ctx, registryKey(acc))
		if err != nil {
			return 0, fmt.Errorf("session: count active: %w", err)
		}
		for sid := range m {
			keys = append(keys, liveKey(sid))
			owner = append(owner, i)
		}
	}
	cut := since.Unix()
	active := make(map[int]bool)
	for start := 0; start < len(keys); start += activeBatch {
		end := min(start+activeBatch, len(keys))
		vals, err := s.reg.MGet(ctx, keys[start:end]...)
		if err != nil {
			return 0, fmt.Errorf("session: count active: %w", err)
		}
		for j, v := range vals {
			if v == nil {
				continue // ended or idle: a stale entry
			}
			if last, err := strconv.ParseInt(string(v), 10, 64); err == nil && last >= cut {
				active[owner[start+j]] = true
			}
		}
	}
	return len(active), nil
}
