// The client of /api/v1. The key (the client id that `mkit init` made) lives in this browser only, and goes in the
// X-API-KEY header, never in a URL or a cookie.
const STORAGE = 'mkit.api-key';

export const key = {
  get() {
    try {
      return localStorage.getItem(STORAGE);
    } catch (e) {
      return null;
    }
  },
  set(value) {
    try {
      localStorage.setItem(STORAGE, value);
    } catch (e) {
      /* private window: the key is asked again next time */
    }
  },
  clear() {
    try {
      localStorage.removeItem(STORAGE);
    } catch (e) {
      /* nothing to clear */
    }
  },
};

export class ApiError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }

  get unauthorized() {
    return this.status === 401;
  }
}

// request('/services') -> the parsed JSON; throws ApiError (status 0: the server did not answer)
export async function request(path, { method = 'GET', body = undefined } = {}) {
  let response;
  try {
    const headers = { 'X-API-KEY': key.get() || '', Accept: 'application/json' };
    if (body !== undefined) headers['Content-Type'] = 'text/yaml'; // the YAML of a service
    response = await fetch(`/api/v1${path}`, { method, headers, body });
  } catch (e) {
    throw new ApiError(0, 'the server did not answer');
  }
  let data = null;
  try {
    data = await response.json();
  } catch (e) {
    data = null;
  }
  if (!response.ok) throw new ApiError(response.status, data?.error?.message || response.statusText);
  return data;
}
