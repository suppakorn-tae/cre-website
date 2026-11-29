export const LOGIN_PATH = '/login';
/** Log-in page after an explicit log out; it shows the logged-out notice. */
export const LOGGED_OUT_PATH = `${LOGIN_PATH}?logged_out=1`;
/** Log-in page after the api ended the session (idle timeout, or signed out from another device). */
export const SESSION_EXPIRED_PATH = `${LOGIN_PATH}?expired=1`;
