/**
 * localStorage flags that set the limits the mock api answers with, so a test or a person can
 * reach the limit without making dozens of rows. The numbers are positive integers, or `none` for
 * no limit, as an admin account has.
 */
export const MAX_PROJECTS_FLAG = 'cre-mock-max-projects';
export const MAX_VERSIONS_FLAG = 'cre-mock-max-versions';

/** The flag value that means no limit: what the api answers for an admin (null). */
export const NO_LIMIT = 'none';

/** The real limits are 3 projects and 36 versions; the mock store seeds more projects than 3, so its default is above them. */
export const MOCK_MAX_PROJECTS = 50;
export const MOCK_MAX_VERSIONS = 36;

/** The flag's value when it is a positive integer, null when it is `none`, else `fallback`. Read on every request. */
export function mockLimit(flag: string, fallback: number): number | null {
  try {
    const raw = globalThis.localStorage?.getItem(flag);
    if (raw === NO_LIMIT) return null;
    const value = Number(raw);
    return Number.isInteger(value) && value > 0 ? value : fallback;
  } catch {
    return fallback;
  }
}
