/** How many of a limited thing the user has, and whether the next one would be refused. */
export type LimitState = {
  count: number;
  max: number;
  /** At or above the limit. Above it can happen when the limit was lowered after the fact. */
  atLimit: boolean;
};

/**
 * The state for a count and the most allowed. `max` is null for an admin, who has no limit, and
 * undefined when it is not known; either way there is no state, so no hint or chip shows and
 * no create action is ever turned off.
 */
export function limitState(count: number, max: number): LimitState;
export function limitState(count: number, max: number | null | undefined): LimitState | undefined;
export function limitState(count: number, max: number | null | undefined): LimitState | undefined {
  return max == null ? undefined : { count, max, atLimit: count >= max };
}
